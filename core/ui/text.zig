//! Text in Discord's own font (gg sans), shaped and drawn by GPUI's text
//! system: `shape_line`, then `ShapedLine::paint`. So shaping, fallback
//! fonts and emoji are Discord's, and each OS's font backend sits behind the
//! same functions.
//!
//! All six entries come from one place in the binary: leyline's
//! `ai/glyph.rs` draws a glyph with exactly this sequence (see the build file).
//! Without them, or if a self-check fails, text falls back to ProFont.

const std = @import("std");
const builds = @import("../builds.zig");
const log = @import("../log.zig");
const element = @import("element.zig");
const font = @import("font.zig");
const mem = @import("../mem.zig");
const offsets = @import("../offsets.zig");
const rust = @import("../rust.zig");

/// A font at one size, as microui's `mu_Font` points to it.
pub const Face = struct {
    size: f32,
    weight: f32,
    /// Height of a line box; the glyphs are centered in it.
    line_height: c_int,
    /// When Discord's text isn't available.
    fallback: *const font.Font,

    pub fn lineHeight(f: *const Face) c_int {
        return if (ready or measure_instead != null) f.line_height else f.fallback.lineHeight();
    }

    /// Width in logical pixels.
    pub fn width(f: *const Face, s: []const u8) f32 {
        if (s.len == 0) return 0;
        if (measure_instead) |m| return m(f, s);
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
/// Context menus' rows.
pub var menu: Face = .{ .size = 14, .weight = 500, .line_height = 18, .fallback = &font.small };
pub var strong: Face = .{ .size = 14, .weight = 600, .line_height = 18, .fallback = &font.small };
pub var title: Face = .{ .size = 20, .weight = 700, .line_height = 26, .fallback = &font.large };

const family = "gg sans";

/// The preview tool's measuring, when there's no Discord.
pub var measure_instead: ?*const fn (f: *const Face, s: []const u8) f32 = null;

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

/// SharedString (SmolStr, 24 bytes). We only make them with SmolStr::new,
/// so longer text is an Arc<str> from Discord's allocator: shape_line moves
/// ours into the ShapedLine, GPUI's line cache keeps a clone for a frame or
/// two, and whoever drops the last one frees it.
const SharedString = extern struct { bytes: [24]u8 align(8) };

var string_fn: *const fn (out: *SharedString, ptr: [*]const u8, len: usize) callconv(.c) *SharedString = undefined;
var font_fn: *const fn (out: *Font, ptr: [*]const u8, len: usize) callconv(.c) *Font = undefined;
var shape_fn: *const fn (out: *ShapedLine, text_system: usize, text: *SharedString, size: f32, runs: [*]const TextRun, runs_len: usize, force_width_tag: u32, force_width: f32, location: *const rust.Location) callconv(.c) *ShapedLine = undefined;
var paint_fn: *const fn (line: *const ShapedLine, x: f32, y: f32, line_height: f32, align_: u8, align_width_tag: u32, align_width: f32, window: *anyopaque, cx: *anyopaque) callconv(.c) ?*anyopaque = undefined;
var drop_fn: *const fn (line: *ShapedLine) callconv(.c) void = undefined;
var text_system_field: usize = 0;
var text_system_check: offsets.Check = .{ .entry = "gpui.window_text_system", .without = "our text uses ProFont, and timers can't redraw it" };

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
    string_fn = @ptrFromInt(at(g.shared_string_new.va));
    font_fn = @ptrFromInt(at(g.font.va));
    shape_fn = @ptrFromInt(at(g.shape_line.va));
    paint_fn = @ptrFromInt(at(g.shaped_line_paint.va));
    drop_fn = @ptrFromInt(at(g.shaped_line_drop.va));
    text_system_field = @intCast(g.window_text_system.value);
    // Discord's text is tried on the first frame that has a window.
    ready = true;
}

/// Called with each window we see, before any text is measured.
pub fn setWindow(w: *anyopaque) void {
    window = w;
    const arc = mem.read(usize, @intFromPtr(w) + text_system_field) orelse 0;
    if (arc == text_system and arc != 0) return;
    // An Arc starts with its strong and weak counts.
    const counts = mem.read([2]usize, arc) orelse .{ 0, 0 };
    const right = counts[0] -% 1 < 1 << 32 and counts[1] -% 1 < 1 << 32;
    text_system_check.saw(right);
    if (text_system_check.wrong()) ready = false;
    text_system = if (right) arc else 0;
}

/// The last window's Arc<WindowTextSystem>.
var text_system: usize = 0;

/// Whether `w` still looks like the window we last drew in.
pub fn isWindow(w: usize) bool {
    const p = mem.read(usize, w + text_system_field) orelse return false;
    return text_system != 0 and p == text_system;
}

/// A face at any size and weight, for plugins.
pub fn face(size: f32, weight: f32) Face {
    const s = std.math.clamp(size, 10, 32);
    return .{ .size = s, .weight = std.math.clamp(weight, 100, 900), .line_height = @intFromFloat(@round(s * 1.3)), .fallback = &font.small };
}

fn shape(out: *ShapedLine, w: *anyopaque, f: *const Face, s: []const u8, color: element.Hsla) bool {
    if (family_font == null) {
        var made: Font = undefined;
        _ = font_fn(&made, family.ptr, family.len);
        family_font = made;
    }
    var key: SharedString = undefined;
    _ = string_fn(&key, s.ptr, s.len);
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
    _ = shape_fn(out, arc + 0x10, &key, f.size, @ptrCast(&run), 1, 0, 0, &rust.location);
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

var paint_failed = false;

fn logOnce(flag: *bool, comptime message: []const u8) void {
    if (flag.*) return;
    flag.* = true;
    log.info(message, .{});
}
