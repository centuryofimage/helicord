//! The controls on the Helicord page, over microui: it tracks hover, focus and
//! layout rows, these decide what things look like. Styled after Discord's
//! settings and Vencord's plugin cards.

const std = @import("std");
const ui = @import("mu.zig");
const text = @import("text.zig");
const mu = ui.mu;
const Ctx = *mu.mu_Context;
pub const Rect = mu.mu_Rect;
pub const Color = mu.mu_Color;

pub const colors = struct {
    pub const text_ = ui.rgb(242, 243, 245);
    pub const muted = ui.rgb(181, 186, 193);
    pub const faint = ui.rgb(148, 155, 164);
    pub const card = ui.rgb(43, 45, 49);
    pub const card_hover = ui.rgb(49, 51, 56);
    pub const field = ui.rgb(30, 31, 34);
    /// `field` is nearly the page's own colour, and a slider has no border.
    pub const track = ui.rgb(78, 80, 88);
    pub const blurple = ui.rgb(88, 101, 242);
    pub const blurple_hover = ui.rgb(71, 82, 196);
    pub const green = ui.rgb(35, 165, 90);
    pub const off = ui.rgb(128, 132, 142);
    pub const white = ui.rgb(255, 255, 255);
    pub const red = ui.rgb(242, 63, 67);
};

/// The next row, `h` high and as wide as the page.
pub fn row(c: Ctx, h: c_int) Rect {
    mu.mu_layout_row(c, 1, &[_]c_int{-1}, h);
    return mu.mu_layout_next(c);
}

/// Extra vertical space, on top of the spacing between rows.
pub fn space(c: Ctx, h: c_int) void {
    // At least 1: microui takes 0 as its default height.
    _ = row(c, @max(1, h - c.style.*.spacing));
}

pub fn line(c: Ctx, s: []const u8, f: *const text.Face, color: Color) void {
    const r = row(c, f.lineHeight());
    ui.text(c, s, f, r.x, r.y, color);
}

pub const Press = struct { hover: bool, clicked: bool };

/// A clickable area. `key` tells it apart from the others on the page.
pub fn area(c: Ctx, key: []const u8, n: usize, r: Rect) Press {
    var k: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&k, "{s}/{d}", .{ key[0..@min(key.len, 40)], n }) catch key;
    const id = mu.mu_get_id(c, name.ptr, @intCast(name.len));
    mu.mu_update_control(c, id, r, 0);
    return .{ .hover = c.hover == id, .clicked = c.mouse_pressed == mu.MU_MOUSE_LEFT and c.focus == id };
}

pub fn toggle(c: Ctx, key: []const u8, n: usize, x: c_int, y: c_int, on: bool, usable: bool) bool {
    const t: Rect = .{ .x = x, .y = y, .w = 40, .h = 24 };
    const p: Press = if (usable) area(c, key, n, t) else .{ .hover = false, .clicked = false };
    var track = if (on) colors.green else colors.off;
    if (p.hover) track = .{ .r = track.r -| 20, .g = track.g -| 20, .b = track.b -| 20, .a = 255 };
    if (!usable) track.a = 90;
    ui.roundRect(c, t, track, 12);
    const kx = if (on) t.x + t.w - 21 else t.x + 3;
    ui.roundRect(c, .{ .x = kx, .y = t.y + 3, .w = 18, .h = 18 }, colors.white, 9);
    return p.clicked;
}

fn textWidth(f: *const text.Face, s: []const u8) c_int {
    return @intFromFloat(@ceil(f.width(s)));
}

pub fn buttonWidth(label: []const u8) c_int {
    return textWidth(&text.body, label) + 28;
}

pub fn button(c: Ctx, label: []const u8, r: Rect) bool {
    const p = area(c, label, 0, r);
    ui.roundRect(c, r, if (p.hover) colors.blurple_hover else colors.blurple, 8);
    ui.text(c, label, &text.body, r.x + @divTrunc(r.w - textWidth(&text.body, label), 2), r.y + @divTrunc(r.h - text.body.lineHeight(), 2), colors.white);
    return p.clicked;
}

/// Choices side by side, one picked. Returns the one clicked.
pub fn segments(c: Ctx, key: []const u8, x0: c_int, y: c_int, labels: []const []const u8, picked: usize) ?usize {
    var x = x0;
    var out: ?usize = null;
    for (labels, 0..) |l, i| {
        const r: Rect = .{ .x = x, .y = y, .w = buttonWidth(l), .h = 32 };
        const p = area(c, key, i, r);
        const on = i == picked;
        ui.roundRect(c, r, if (on) colors.blurple else if (p.hover) colors.card_hover else colors.card, 8);
        ui.text(c, l, &text.body, r.x + 14, r.y + 7, if (on) colors.white else colors.muted);
        if (p.clicked) out = i;
        x += r.w + 8;
    }
    return out;
}

/// One choice of a list, with a radio dot.
pub fn radio(c: Ctx, key: []const u8, n: usize, label: []const u8, on: bool) bool {
    const r = row(c, 28);
    const p = area(c, key, n, r);
    ui.roundRect(c, .{ .x = r.x, .y = r.y + 4, .w = 20, .h = 20 }, if (on) colors.blurple else colors.off, 10);
    if (!on) ui.roundRect(c, .{ .x = r.x + 2, .y = r.y + 6, .w = 16, .h = 16 }, colors.field, 8);
    if (on) ui.roundRect(c, .{ .x = r.x + 6, .y = r.y + 10, .w = 8, .h = 8 }, colors.white, 4);
    ui.text(c, label, &text.body, r.x + 30, r.y + 5, if (on or p.hover) colors.text_ else colors.muted);
    return p.clicked;
}

pub fn slider(c: Ctx, key: []const u8, value: c_int, min: c_int, max: c_int) ?c_int {
    const r = row(c, 24);
    const id = mu.mu_get_id(c, key.ptr, @intCast(key.len));
    const w = r.w - 72;
    mu.mu_update_control(c, id, .{ .x = r.x, .y = r.y, .w = w, .h = r.h }, 0);
    var v = std.math.clamp(value, min, max);
    const range = @max(1, max - min);
    if (c.focus == id and (c.mouse_down | c.mouse_pressed) & mu.MU_MOUSE_LEFT != 0 and c.mouse_pos.x > -0x10000) {
        const at = std.math.clamp(c.mouse_pos.x - r.x - 8, 0, w - 16);
        v = min + @divTrunc(at * range + @divTrunc(w - 16, 2), w - 16);
    }
    const pos = @divTrunc((v - min) * (w - 16), range);
    ui.roundRect(c, .{ .x = r.x, .y = r.y + 8, .w = w, .h = 8 }, colors.track, 4);
    ui.roundRect(c, .{ .x = r.x, .y = r.y + 8, .w = pos + 8, .h = 8 }, colors.blurple, 4);
    ui.roundRect(c, .{ .x = r.x + pos, .y = r.y + 4, .w = 16, .h = 16 }, colors.white, 8);
    var buf: [16]u8 = undefined;
    ui.text(c, std.fmt.bufPrint(&buf, "{d}", .{v}) catch "", &text.body, r.x + w + 14, r.y + 3, colors.muted);
    return if (v != value) v else null;
}

/// A line of editable text. The caret is always at the end.
pub const Field = struct {
    buf: [1000]u8 = undefined,
    len: usize = 0,

    pub fn value(f: *const Field) []const u8 {
        return f.buf[0..f.len];
    }

    pub fn set(f: *Field, s: []const u8) void {
        f.len = @min(s.len, f.buf.len);
        @memcpy(f.buf[0..f.len], s[0..f.len]);
    }

    fn type_(f: *Field, s: []const u8) bool {
        if (s.len == 0 or s[0] < 0x20 or s[0] == 0x7f or f.len + s.len > f.buf.len) return false;
        @memcpy(f.buf[f.len..][0..s.len], s);
        f.len += s.len;
        return true;
    }

    fn erase(f: *Field) bool {
        if (f.len == 0) return false;
        f.len -= 1;
        // Back over the rest of a UTF-8 sequence.
        while (f.len > 0 and f.buf[f.len] & 0xc0 == 0x80) f.len -= 1;
        return true;
    }
};

/// The field keys go to, if any. A click anywhere else clears it, so keys are
/// never kept from Discord once the user has moved on.
pub var focused: ?*Field = null;

pub const KeyUse = struct { taken: bool, edited: bool = false };

/// Keys while a field is focused. Shortcuts pass through to Discord and end
/// the editing, since they may well leave the page.
pub fn typeKey(name: []const u8, typed: []const u8, control: bool, alt: bool) KeyUse {
    const f = focused orelse return .{ .taken = false };
    if (std.mem.eql(u8, name, "backspace")) {
        if (!control) return .{ .taken = true, .edited = f.erase() };
        const had = f.len > 0;
        f.len = 0;
        return .{ .taken = true, .edited = had };
    }
    if (std.mem.eql(u8, name, "escape") or std.mem.eql(u8, name, "enter")) {
        focused = null;
        return .{ .taken = true, .edited = true };
    }
    // AltGr types with both held.
    if (typed.len == 0 or control != alt) {
        if (control or alt) focused = null;
        return .{ .taken = false, .edited = control or alt };
    }
    return .{ .taken = true, .edited = f.type_(typed) };
}

pub fn field(c: Ctx, f: *Field, r: Rect, placeholder: []const u8) void {
    const p = area(c, "field", @intFromPtr(f), r);
    if (p.clicked) {
        focused = f;
    } else if (c.mouse_pressed != 0 and focused == f) {
        focused = null;
    }
    const on = focused == f;
    ui.roundRect(c, r, if (on) colors.blurple else colors.card_hover, 8);
    ui.roundRect(c, .{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = r.h - 2 }, colors.field, 7);
    const y = r.y + @divTrunc(r.h - text.body.lineHeight(), 2);
    if (f.len == 0 and !on) return ui.text(c, placeholder, &text.body, r.x + 12, y, colors.faint);
    // Show the end of what doesn't fit, where the typing happens.
    var s = f.value();
    while (s.len > 0 and textWidth(&text.body, s) > r.w - 28) {
        s = s[1..];
        while (s.len > 0 and s[0] & 0xc0 == 0x80) s = s[1..];
    }
    if (s.len > 0) ui.text(c, s, &text.body, r.x + 12, y, colors.text_);
    if (on) ui.roundRect(c, .{ .x = r.x + 13 + textWidth(&text.body, s), .y = y, .w = 1, .h = text.body.lineHeight() }, colors.text_, 0);
}

/// Word-wrapped text in at most `max_lines`, with "..." when it's cut.
/// Returns the number of lines.
pub fn wrapped(c: ?Ctx, s: []const u8, f: *const text.Face, x: c_int, y: c_int, w: c_int, max_lines: usize, color: Color) usize {
    var rest = std.mem.trim(u8, s, " \n");
    var n: usize = 0;
    while (rest.len > 0 and n < max_lines) : (n += 1) {
        var end = fitting(rest, f, w);
        const last = n + 1 == max_lines and end < rest.len;
        var buf: [400]u8 = undefined;
        var shown = rest[0..end];
        if (last) {
            while (end > 0) : (end -= 1) {
                shown = std.fmt.bufPrint(&buf, "{s}...", .{std.mem.trimEnd(u8, rest[0..end], " ,.")}) catch break;
                if (textWidth(f, shown) <= w) break;
            }
        }
        if (c) |ctx| ui.text(ctx, shown, f, x, y + @as(c_int, @intCast(n)) * f.lineHeight(), color);
        rest = std.mem.trimStart(u8, rest[@min(@max(end, 1), rest.len)..], " \n");
    }
    return n;
}

/// How much of `s` fits on a line of `w`, ending at a word if it can.
fn fitting(s: []const u8, f: *const text.Face, w: c_int) usize {
    var end: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const stop = std.mem.indexOfAnyPos(u8, s, i + 1, " \n") orelse s.len;
        if (textWidth(f, s[0..stop]) > w) break;
        end = stop;
        if (stop < s.len and s[stop] == '\n') break;
        i = stop;
    }
    return if (end > 0) end else std.mem.indexOfScalar(u8, s, ' ') orelse s.len;
}

pub const icons = struct {
    const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\"><path fill-rule=\"evenodd\" d=\"";
    // Drawn for Helicord.
    pub const info = head ++ "M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm0 2a8 8 0 1 1 0 16 8 8 0 0 1 0-16Zm-1 6h2v7h-2v-7Zm0-3h2v2h-2V7Z\"/></svg>";
    pub const gear = head ++ "M10.5 2h3l.5 2.6 1.9.8L18 3.9 20.1 6l-1.5 2.1.8 1.9 2.6.5v3l-2.6.5-.8 1.9 1.5 2.1-2.1 2.1-2.1-1.5-1.9.8-.5 2.6h-3l-.5-2.6-1.9-.8L6 20.1 3.9 18l1.5-2.1-.8-1.9L2 13.500v-3l2.6-.5.8-1.9L3.900 6 6 3.900l2.100 1.500 1.900-.800ZM12 8.500a3.500 3.500 0 1 0 0 7 3.500 3.500 0 0 0 0-7Z\"/></svg>";
    pub const back = head ++ "M15.700 4.300a1 1 0 0 1 0 1.400L9.400 12l6.300 6.300a1 1 0 0 1-1.400 1.400l-7-7a1 1 0 0 1 0-1.400l7-7a1 1 0 0 1 1.400 0Z\"/></svg>";
    pub const search = head ++ "M10 3a7 7 0 1 0 4.200 12.600l5.100 5.100 1.400-1.400-5.100-5.100A7 7 0 0 0 10 3Zm0 2a5 5 0 1 1 0 10 5 5 0 0 1 0-10Z\"/></svg>";
};

test "wrapping" {
    // ProFont, 6 px a character.
    const f = &text.body;
    const cell = textWidth(f, "a");
    const s = "one two three four";
    try std.testing.expectEqual(7, fitting(s, f, cell * 8));
    try std.testing.expectEqual(3, wrapped(null, s, f, 0, 0, cell * 8, 5, colors.text_));
    try std.testing.expectEqual(2, wrapped(null, s, f, 0, 0, cell * 8, 2, colors.text_));
    try std.testing.expectEqual(1, wrapped(null, "unbreakable", f, 0, 0, cell * 3, 1, colors.text_));
}

test "typing" {
    var f: Field = .{};
    focused = &f;
    try std.testing.expect(typeKey("a", "a", false, false).taken);
    _ = typeKey("e", "\u{e9}", false, false);
    try std.testing.expectEqualStrings("a\u{e9}", f.value());
    _ = typeKey("backspace", "", false, false);
    try std.testing.expectEqualStrings("a", f.value());
    // A shortcut isn't ours, and leaves the field.
    try std.testing.expect(!typeKey("k", "", true, false).taken);
    try std.testing.expectEqual(null, focused);
    try std.testing.expect(!typeKey("a", "a", false, false).taken);
}
