//! Tooltips for plugins' elements: one bubble, drawn by an overlay that's the
//! last child of the window's outermost Div, so it's painted after everything
//! beside it and no list clips it. Discord's own popups still go on top.

const std = @import("std");
const element = @import("element.zig");
const input = @import("input.zig");
const text = @import("text.zig");
const ui = @import("mu.zig");
const slots = @import("../slots.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");
const thread = @import("../thread.zig");

/// What to show, and the box in the window it's about.
pub const Tip = struct { text: []const u8, about: element.Bounds };

var ask: *const fn (at: [2]f32) ?Tip = undefined;

/// `current` is asked on every frame, with the cursor's position.
pub fn start(on_ui: thread.Ui, current: *const fn (at: [2]f32) ?Tip) void {
    ask = current;
    const slot = slots.get("window") orelse return;
    _ = watch.add(on_ui, .{ .selector = slot.selector, .add = .{ .element = element.any(Bubble, &bubble) }, .prepend = slot.place == .first });
}

const pad_x = 12;
const pad_y = 8;
const gap = 8;
/// From the window's edges.
const margin = 8;
const max_lines = 12;

const Bubble = struct {
    base: element.Base = .{},
    placed: bool = false,

    pub fn size(_: *Bubble) [2]f32 {
        return .{ 0, 0 };
    }

    pub fn overlay(_: *Bubble) bool {
        return true;
    }

    pub fn draw(self: *Bubble, p: *element.Painter) void {
        // Other windows have a root too; the cursor is in this one only.
        if (@intFromPtr(p.window) != input.knownWindow()) return;
        const tip = ask(input.mouse) orelse return;
        if (tip.text.len == 0) return;

        const f = text.face(14, 500);
        var w: f32 = 0;
        var n: f32 = 0;
        var lines = std.mem.splitScalar(u8, tip.text, '\n');
        while (lines.next()) |l| {
            if (n == max_lines) break;
            w = @max(w, f.width(l));
            n += 1;
        }
        const lh: f32 = @floatFromInt(f.lineHeight());
        const box = place(tip.about, .{ @ceil(w) + 2 * pad_x, n * lh + 2 * pad_y }, .{ self.base.bounds.w, self.base.bounds.h });

        p.rect(box.x - 1, box.y - 1, box.w + 2, box.h + 2, ui.hsla(ui.rgb(63, 65, 71)), 9);
        p.rect(box.x, box.y, box.w, box.h, ui.hsla(ui.rgb(17, 18, 20)), 8);
        lines.reset();
        var y = box.y + pad_y;
        while (lines.next()) |l| : (y += lh) {
            if (y >= box.y + box.h - pad_y) break;
            f.draw(p, box.x + pad_x, y, l, ui.hsla(ui.rgb(242, 243, 245)));
        }
        if (!self.placed) {
            self.placed = true;
            log.info("tooltip: first shown at {d:.0},{d:.0}, {d:.0}x{d:.0}", .{ box.x, box.y, box.w, box.h });
        }
    }
};
var bubble: Bubble = .{};

/// Centered above what it's about, or below when there's no room, and inside
/// the window.
fn place(about: element.Bounds, size: [2]f32, window: [2]f32) element.Bounds {
    const x = about.x + (about.w - size[0]) / 2;
    const above = about.y - gap - size[1];
    return .{
        .x = @round(@max(margin, @min(x, window[0] - margin - size[0]))),
        .y = @round(if (above >= margin) above else about.y + about.h + gap),
        .w = size[0],
        .h = size[1],
    };
}

test "tooltips stay in the window" {
    const window = .{ 1000, 600 };
    const b = place(.{ .x = 100, .y = 300, .w = 40, .h = 20 }, .{ 60, 34 }, window);
    try std.testing.expectEqual(element.Bounds{ .x = 90, .y = 258, .w = 60, .h = 34 }, b);
    // At the top it goes below, at the sides it's pushed in.
    const top = place(.{ .x = 0, .y = 10, .w = 20, .h = 20 }, .{ 60, 34 }, window);
    try std.testing.expectEqual(element.Bounds{ .x = 8, .y = 38, .w = 60, .h = 34 }, top);
    const right = place(.{ .x = 980, .y = 300, .w = 20, .h = 20 }, .{ 60, 34 }, window);
    try std.testing.expectEqual(@as(f32, 932), right.x);
}
