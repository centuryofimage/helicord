//! microui (core/ui/microui) as the immediate-mode UI inside our elements.
//!
//! microui does layout and widget state (hover, focus, clicks) and produces
//! a list of draw commands; it doesn't draw. `paint` turns the commands into
//! our quads and Discord's text (text.zig).
//!
//! When frames run: not in GPUI's paint. An element runs a frame when input
//! arrives (and once before its first layout), compares the command list
//! with the last one, and asks GPUI for a redraw only if it changed; paint
//! replays the commands. So a button's action runs inside the input hook,
//! never while GPUI draws, and GPUI's view caches can replay our last paint.
//!
//! Coordinates are the element's own (0, 0 at its top left), in whole
//! logical pixels.

const std = @import("std");
pub const mu = @import("microui");
const element = @import("element.zig");
const font = @import("font.zig");
const text_ = @import("text.zig");
const thread = @import("../thread.zig");
const Face = text_.Face;

/// One context for all our UI. 300 KB, mostly the command list.
pub var ctx: mu.mu_Context = undefined;

pub fn init() void {
    mu.mu_init(&ctx);
    ctx.text_width = &textWidth;
    ctx.text_height = &textHeight;
    ctx.draw_frame = &drawFrame;
    const s = &ctx._style;
    s.font = fontPtr(&text_.body);
    s.size = .{ .x = 68, .y = text_.body.lineHeight() };
    s.padding = 8;
    s.spacing = 8;
    // Close to Discord's dark theme.
    s.colors[mu.MU_COLOR_TEXT] = rgb(242, 243, 245);
    s.colors[mu.MU_COLOR_BORDER] = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    s.colors[mu.MU_COLOR_WINDOWBG] = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    s.colors[mu.MU_COLOR_PANELBG] = rgb(43, 45, 49);
    s.colors[mu.MU_COLOR_BUTTON] = rgb(88, 101, 242);
    s.colors[mu.MU_COLOR_BUTTONHOVER] = rgb(71, 82, 196);
    s.colors[mu.MU_COLOR_BUTTONFOCUS] = rgb(60, 69, 165);
    s.colors[mu.MU_COLOR_BASE] = rgb(30, 31, 34);
    s.colors[mu.MU_COLOR_BASEHOVER] = rgb(36, 37, 41);
    s.colors[mu.MU_COLOR_BASEFOCUS] = rgb(43, 45, 49);
}

pub fn rgb(r: u8, g: u8, b: u8) mu.mu_Color {
    return .{ .r = r, .g = g, .b = b, .a = 255 };
}

pub fn fontPtr(f: *const Face) mu.mu_Font {
    return @ptrCast(@constCast(f));
}

fn fontOf(f: mu.mu_Font) *const Face {
    return @ptrCast(@alignCast(f));
}

fn textWidth(f: mu.mu_Font, s: [*c]const u8, len: c_int) callconv(.c) c_int {
    const n: usize = if (len < 0) std.mem.len(s) else @intCast(len);
    return @intFromFloat(@ceil(fontOf(f).width(s[0..n])));
}

fn textHeight(f: mu.mu_Font) callconv(.c) c_int {
    return fontOf(f).lineHeight();
}

/// Hash of the command list from the last frame.
var last_hash: u64 = 0;

/// Runs one frame of `build`; true if what it draws differs from the frame
/// before.
pub fn frame(on_ui: thread.Ui, build: *const fn (thread.Ui, *mu.mu_Context) void) bool {
    mu.mu_begin(&ctx);
    build(on_ui, &ctx);
    mu.mu_end(&ctx);
    const h = std.hash.Wyhash.hash(0, ctx.command_list.items[0..@intCast(ctx.command_list.idx)]);
    defer last_hash = h;
    return h != last_hash;
}

// microui's commands carry no corner radius, so rounded boxes are a command
// type of our own, clipped the way microui clips icons.
const command_round = mu.MU_COMMAND_MAX;
const RoundCommand = extern struct {
    base: mu.mu_BaseCommand,
    rect: mu.mu_Rect,
    color: mu.mu_Color,
    radius: c_int,
};
/// An SVG in one color, for icons. The source must outlive the frame.
const command_svg = mu.MU_COMMAND_MAX + 1;
const SvgCommand = extern struct {
    base: mu.mu_BaseCommand,
    rect: mu.mu_Rect,
    color: mu.mu_Color,
    len: c_int,
    source: [*]const u8,
};

pub fn svg(c: *mu.mu_Context, r: mu.mu_Rect, source: []const u8, color: mu.mu_Color) void {
    const cmd: *align(1) SvgCommand = @ptrCast(mu.mu_push_command(c, command_svg, @sizeOf(SvgCommand)));
    cmd.rect = r;
    cmd.color = color;
    cmd.len = @intCast(source.len);
    cmd.source = source.ptr;
}

// Commands aren't aligned (text commands have any length), hence align(1).
const unclipped: mu.mu_Rect = .{ .x = 0, .y = 0, .w = 0x1000000, .h = 0x1000000 };

pub fn roundRect(c: *mu.mu_Context, r: mu.mu_Rect, color: mu.mu_Color, radius: c_int) void {
    if (color.a == 0) return;
    const clipped = mu.mu_check_clip(c, r);
    if (clipped == mu.MU_CLIP_ALL) return;
    if (clipped == mu.MU_CLIP_PART) mu.mu_set_clip(c, mu.mu_get_clip_rect(c));
    const cmd: *align(1) RoundCommand = @ptrCast(mu.mu_push_command(c, command_round, @sizeOf(RoundCommand)));
    cmd.rect = r;
    cmd.color = color;
    cmd.radius = radius;
    if (clipped != 0) mu.mu_set_clip(c, unclipped);
}

/// Widget backgrounds: rounded, no border.
fn drawFrame(c: [*c]mu.mu_Context, r: mu.mu_Rect, colorid: c_int) callconv(.c) void {
    roundRect(c, r, c.*.style.*.colors[@intCast(colorid)], 4);
}

/// Text at (x, y) in `f`, without going through the layout.
pub fn text(c: *mu.mu_Context, s: []const u8, f: *const Face, x: c_int, y: c_int, color: mu.mu_Color) void {
    mu.mu_draw_text(c, fontPtr(f), s.ptr, @intCast(s.len), .{ .x = x, .y = y }, color);
}

/// Draws the last frame's commands.
pub fn paint(p: *element.Painter) void {
    var cmd: [*c]mu.mu_Command = null;
    defer p.clip = null;
    while (mu.mu_next_command(&ctx, &cmd) != 0) {
        const c: *align(1) const mu.mu_Command = @ptrCast(cmd);
        switch (c.type) {
            mu.MU_COMMAND_CLIP => p.clip = if (c.clip.rect.w >= unclipped.w) null else bounds(c.clip.rect),
            mu.MU_COMMAND_RECT => fill(p, c.rect.rect, c.rect.color, 0),
            mu.MU_COMMAND_TEXT => {
                const s = std.mem.span(@as([*:0]const u8, @ptrCast(&c.text.str)));
                fontOf(c.text.font).draw(p, @floatFromInt(c.text.pos.x), @floatFromInt(c.text.pos.y), s, hsla(c.text.color));
            },
            mu.MU_COMMAND_ICON => icon(p, c.icon),
            command_round => {
                const r: *align(1) const RoundCommand = @ptrCast(c);
                fill(p, r.rect, r.color, @floatFromInt(r.radius));
            },
            command_svg => {
                const s: *align(1) const SvgCommand = @ptrCast(c);
                const b = bounds(s.rect);
                p.svg(b.x, b.y, b.w, b.h, s.source[0..@intCast(s.len)], hsla(s.color));
            },
            else => {},
        }
    }
}

/// The last frame as HTML, for the preview tool.
pub fn writeHtml(w: *std.Io.Writer) !void {
    var cmd: [*c]mu.mu_Command = null;
    while (mu.mu_next_command(&ctx, &cmd) != 0) {
        const c: *align(1) const mu.mu_Command = @ptrCast(cmd);
        switch (c.type) {
            mu.MU_COMMAND_RECT => try htmlBox(w, c.rect.rect, c.rect.color, 0),
            command_round => {
                const r: *align(1) const RoundCommand = @ptrCast(c);
                try htmlBox(w, r.rect, r.color, r.radius);
            },
            mu.MU_COMMAND_TEXT => {
                const f = fontOf(c.text.font);
                try w.print("<div style='left:{d}px;top:{d}px;font-size:{d}px;font-weight:{d};line-height:{d}px;color:", .{ c.text.pos.x, c.text.pos.y, f.size, f.weight, f.lineHeight() });
                try htmlColor(w, c.text.color);
                try w.writeAll("'>");
                for (std.mem.span(@as([*:0]const u8, @ptrCast(&c.text.str)))) |ch| switch (ch) {
                    '<' => try w.writeAll("&lt;"),
                    '&' => try w.writeAll("&amp;"),
                    else => try w.writeByte(ch),
                };
                try w.writeAll("</div>\n");
            },
            command_svg => {
                const s: *align(1) const SvgCommand = @ptrCast(c);
                try w.print("<div class=i style='left:{d}px;top:{d}px;width:{d}px;height:{d}px;fill:", .{ s.rect.x, s.rect.y, s.rect.w, s.rect.h });
                try htmlColor(w, s.color);
                try w.print("'>{s}</div><style>.i svg{{width:100%;height:100%}}</style>\n", .{s.source[0..@intCast(s.len)]});
            },
            else => {},
        }
    }
}

fn htmlBox(w: *std.Io.Writer, r: mu.mu_Rect, color: mu.mu_Color, radius: c_int) !void {
    try w.print("<div style='left:{d}px;top:{d}px;width:{d}px;height:{d}px;border-radius:{d}px;background:", .{ r.x, r.y, r.w, r.h, radius });
    try htmlColor(w, color);
    try w.writeAll("'></div>\n");
}

fn htmlColor(w: *std.Io.Writer, c: mu.mu_Color) !void {
    try w.print("#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b, c.a });
}

fn bounds(r: mu.mu_Rect) element.Bounds {
    return .{ .x = @floatFromInt(r.x), .y = @floatFromInt(r.y), .w = @floatFromInt(r.w), .h = @floatFromInt(r.h) };
}

fn fill(p: *element.Painter, r: mu.mu_Rect, color: mu.mu_Color, radius: f32) void {
    const b = bounds(r);
    p.rect(b.x, b.y, b.w, b.h, hsla(color), radius);
}

fn icon(p: *element.Painter, i: mu.mu_IconCommand) void {
    if (i.id == mu.MU_ICON_CHECK) {
        const r = i.rect;
        return fill(p, .{ .x = r.x + 4, .y = r.y + 4, .w = r.w - 8, .h = r.h - 8 }, i.color, 2);
    }
    const glyph: []const u8 = switch (i.id) {
        mu.MU_ICON_CLOSE => "x",
        mu.MU_ICON_COLLAPSED => "+",
        mu.MU_ICON_EXPANDED => "-",
        else => return,
    };
    const f = &font.small;
    const x = i.rect.x + @divTrunc(i.rect.w - @as(c_int, @intCast(f.width(glyph))), 2);
    const y = i.rect.y + @divTrunc(i.rect.h - @as(c_int, f.lineHeight()), 2);
    p.text(@floatFromInt(x), @floatFromInt(y), glyph, f, 1, hsla(i.color));
}

pub fn hsla(c: mu.mu_Color) element.Hsla {
    const r = @as(f32, @floatFromInt(c.r)) / 255;
    const g = @as(f32, @floatFromInt(c.g)) / 255;
    const b = @as(f32, @floatFromInt(c.b)) / 255;
    const a = @as(f32, @floatFromInt(c.a)) / 255;
    const max = @max(r, g, b);
    const min = @min(r, g, b);
    const l = (max + min) / 2;
    if (max == min) return .{ .h = 0, .s = 0, .l = l, .a = a };
    const d = max - min;
    const s = if (l > 0.5) d / (2 - max - min) else d / (max + min);
    var h = if (max == r) (g - b) / d + (if (g < b) @as(f32, 6) else 0) else if (max == g) (b - r) / d + 2 else (r - g) / d + 4;
    h /= 6;
    return .{ .h = h, .s = s, .l = l, .a = a };
}

test "hsla" {
    const c = hsla(rgb(88, 101, 242));
    try std.testing.expectApproxEqAbs(@as(f32, 235.0 / 360.0), c.h, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.65), c.l, 0.01);
}
