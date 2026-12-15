//! Text in Discord's own font (gg sans), shaped and drawn by GPUI's text
//! system: `shape_line`, then `ShapedLine::paint`. So shaping, fallback
//! fonts and emoji are Discord's, and each OS's font backend sits behind the
//! same functions.
//!
//! All five entries come from one place in the binary: leyline's
//! `ai/glyph.rs` draws a glyph with exactly this sequence (see the build file).
//! Without them, or if a self-check fails, text falls back to ProFont.

const std = @import("std");
const builds = @import("../builds.zig");
const log = @import("../log.zig");
const element = @import("element.zig");
const font = @import("font.zig");

/// A font at one size, as microui's `mu_Font` points to it.
pub const Face = struct {
    size: f32,
    weight: f32,
    /// Height of a line box; the glyphs are centered in it.
    line_height: c_int,
    /// When Discord's text isn't available.
    fallback: *const font.Font,

    pub fn lineHeight(f: *const Face) c_int {
        return if (ready) f.line_height else f.fallback.lineHeight();
    }

    /// Width in logical pixels.
    pub fn width(f: *const Face, s: []const u8) f32 {
        if (s.len == 0) return 0;
        if (ready) if (window) |w| {
            var line: ShapedLine = undefined;
            if (shape(&line, w, f, s, element.white)) {
                defer drop_fn(&line);
                return layoutOf(&line).width;
            }
        };
        return @floatFromInt(f.fallback.width(s));
    }

    pub fn draw(f: *const Face, p: *element.Painter, x: f32, y: f32, s: []const u8, color: element.Hsla) void {
        if (s.len == 0) return;
        if (ready) {
            var line: ShapedLine = undefined;
            if (shape(&line, p.window, f, s, color)) {
                defer drop_fn(&line);
                const err = paint_fn(&line, p.origin.x + x, p.origin.y + y, @floatFromInt(f.line_height), 0, 0, 0, p.window, p.cx);
                if (err != null) logOnce(&paint_failed, "text: a line didn't paint");
                return;
            }
        }
        const fy = y + @as(f32, @floatFromInt(f.lineHeight() - f.fallback.lineHeight())) / 2;
        p.text(x, fy, s, f.fallback, 1, color);
    }
};

pub var body: Face = .{ .size = 14, .weight = 400, .line_height = 18, .fallback = &font.small };
pub var strong: Face = .{ .size = 14, .weight = 600, .line_height = 18, .fallback = &font.small };
pub var title: Face = .{ .size = 20, .weight = 700, .line_height = 26, .fallback = &font.large };

const family = "gg sans";

// ---- GPUI ------------------------------------------------------------------

/// GPUI's ShapedLine in Discord's fork: text (SharedString), layout
/// (Arc<LineLayout>) at +0x18, then SmallVec<[DecorationRun; 32]>, whose
/// capacity is at +0xba0. ShapedLine::paint reads exactly that.
const ShapedLine = extern struct { bytes: [0xba8]u8 align(8) };

/// LineLayout, behind the Arc (data at +0x10): runs, len, then these.
const LineLayout = extern struct {
    runs: [3]usize,
    len: usize,
    font_size: f32,
    width: f32,
};

fn layoutOf(line: *const ShapedLine) *const LineLayout {
    const arc = std.mem.readInt(usize, line.bytes[0x18..0x20], .little);
    return @ptrFromInt(arc + 0x10);
}

/// gpui::Font: family SharedString, features Arc, fallbacks Option<Arc>,
/// weight f32 at +0x28, style u8 at +0x2c.
const Font = extern struct { bytes: [48]u8 align(8) };

/// gpui::TextRun, upstream's layout (the glyph.rs caller fills the same
/// offsets): color, font, len, then three Options whose None we write.
const TextRun = extern struct {
    color: element.Hsla,
    font: Font,
    len: usize,
    /// Option<StrikethroughStyle>: 2 in the first word is None.
    strikethrough: [24]u8 align(4),
    /// Option<UnderlineStyle>: 2 in the first word is None.
    underline: [28]u8 align(4),
    /// Option<Hsla>: 0 in the first word is None.
    background: [20]u8 align(4),

    comptime {
        std.debug.assert(@offsetOf(TextRun, "font") == 0x10);
        std.debug.assert(@offsetOf(TextRun, "len") == 0x40);
        std.debug.assert(@offsetOf(TextRun, "strikethrough") == 0x48);
        std.debug.assert(@offsetOf(TextRun, "underline") == 0x60);
        std.debug.assert(@offsetOf(TextRun, "background") == 0x7c);
        std.debug.assert(@sizeOf(TextRun) == 0x90);
    }
};

/// SharedString (SmolStr, 24 bytes): first byte 0..=23 is an inline length
/// with the text at +1; 24 is a &'static str at +8.
const SharedString = extern struct { bytes: [24]u8 align(8) };

var font_fn: *const fn (out: *Font, ptr: [*]const u8, len: usize) callconv(.c) *Font = undefined;
var shape_fn: *const fn (out: *ShapedLine, text_system: usize, text: *SharedString, size: f32, runs: [*]const TextRun, runs_len: usize, force_width_tag: u32, force_width: f32, location: *const anyopaque) callconv(.c) *ShapedLine = undefined;
var paint_fn: *const fn (line: *const ShapedLine, x: f32, y: f32, line_height: f32, align_: u8, align_width_tag: u32, align_width: f32, window: *anyopaque, cx: *anyopaque) callconv(.c) ?*anyopaque = undefined;
var drop_fn: *const fn (line: *ShapedLine) callconv(.c) void = undefined;
var text_system_field: usize = 0;
var location: *const anyopaque = undefined;

/// Set once the addresses are in and the first shaped line passed its check.
var ready = false;
var checked = false;
/// gg sans, made on first use and never dropped. Runs get bitwise copies
/// with their own weight: copies aren't dropped either, so the references
/// inside stay counted once.
var family_font: ?Font = null;

/// The window our text measures against: the last one we laid out or drew in.
pub var window: ?*anyopaque = null;

pub fn init(b: *const builds.Build, at: *const fn (u64) usize) void {
    const g = b.gpui;
    font_fn = @ptrFromInt(at(g.font.va));
    shape_fn = @ptrFromInt(at(g.shape_line.va));
    paint_fn = @ptrFromInt(at(g.shaped_line_paint.va));
    drop_fn = @ptrFromInt(at(g.shaped_line_drop.va));
    text_system_field = @intCast(g.window_text_system.value);
    location = @ptrFromInt(at(g.track_caller_location.va));
    // Discord's text is tried on the first frame that has a window.
    ready = true;
}

/// Called with each window we see, before any text is measured.
pub fn setWindow(w: *anyopaque) void {
    window = w;
}

fn shape(out: *ShapedLine, w: *anyopaque, f: *const Face, s: []const u8, color: element.Hsla) bool {
    if (family_font == null) {
        var made: Font = undefined;
        _ = font_fn(&made, family.ptr, family.len);
        family_font = made;
    }
    var key = sharedString(s) orelse return false;
    var run: TextRun = .{
        .color = color,
        .font = family_font.?,
        .len = s.len,
        .strikethrough = @splat(0),
        .underline = @splat(0),
        .background = @splat(0),
    };
    std.mem.writeInt(u32, run.font.bytes[0x28..0x2c], @bitCast(f.weight), .little);
    std.mem.writeInt(u32, run.strikethrough[0..4], 2, .little);
    std.mem.writeInt(u32, run.underline[0..4], 2, .little);
    const arc = @as(*const usize, @ptrFromInt(@intFromPtr(w) + text_system_field)).*;
    _ = shape_fn(out, arc + 0x10, &key, f.size, @ptrCast(&run), 1, 0, 0, location);
    if (!checked) {
        checked = true;
        const l = layoutOf(out);
        if (l.font_size != f.size or !(l.width > 0 and l.width < 100 * @as(f32, @floatFromInt(s.len)))) {
            log.info("text: shaped line looks wrong (font_size {d}, width {d}); using ProFont", .{ l.font_size, l.width });
            drop_fn(out);
            ready = false;
            return false;
        }
        log.info("text: Discord's text works (\"{s}\" at {d}px is {d:.1}px wide)", .{ s, f.size, l.width });
    }
    return true;
}

// GPUI's line cache keeps the SharedString of every line it shapes, across
// frames. Short text goes inline (copied); longer text is interned here and
// handed over as &'static str, so it must never move or be freed.
var arena: [64 * 1024]u8 = undefined;
var arena_used: usize = 0;
var interned: [1024]struct { hash: u64 = 0, start: u32 = 0, len: u32 = 0 } = @splat(.{});

fn sharedString(s: []const u8) ?SharedString {
    var out: SharedString = .{ .bytes = @splat(0) };
    if (s.len <= 23) {
        out.bytes[0] = @intCast(s.len);
        @memcpy(out.bytes[1..][0..s.len], s);
        return out;
    }
    const kept = intern(s) orelse {
        logOnce(&arena_full, "text: string table full, long text not drawn");
        return null;
    };
    out.bytes[0] = 24;
    std.mem.writeInt(usize, out.bytes[8..16], @intFromPtr(kept.ptr), .little);
    std.mem.writeInt(usize, out.bytes[16..24], kept.len, .little);
    return out;
}

fn intern(s: []const u8) ?[]const u8 {
    const h = std.hash.Wyhash.hash(0, s) | 1;
    var i: usize = @intCast(h % interned.len);
    for (0..interned.len) |_| {
        const e = &interned[i];
        if (e.hash == 0) {
            if (arena_used + s.len > arena.len) return null;
            const dest = arena[arena_used..][0..s.len];
            @memcpy(dest, s);
            e.* = .{ .hash = h, .start = @intCast(arena_used), .len = @intCast(s.len) };
            arena_used += s.len;
            return dest;
        }
        if (e.hash == h and std.mem.eql(u8, arena[e.start..][0..e.len], s)) return arena[e.start..][0..e.len];
        i = (i + 1) % interned.len;
    }
    return null;
}

var paint_failed = false;
var arena_full = false;

fn logOnce(flag: *bool, comptime message: []const u8) void {
    if (flag.*) return;
    flag.* = true;
    log.info(message, .{});
}

test "short strings go inline, long ones are interned once" {
    const a = sharedString("hello").?;
    try std.testing.expectEqual(@as(u8, 5), a.bytes[0]);
    try std.testing.expectEqualStrings("hello", a.bytes[1..6]);
    const long = "a description longer than twenty-three bytes";
    const b = sharedString(long).?;
    const c = sharedString(long).?;
    try std.testing.expectEqual(@as(u8, 24), b.bytes[0]);
    try std.testing.expectEqualSlices(u8, &b.bytes, &c.bytes);
}
