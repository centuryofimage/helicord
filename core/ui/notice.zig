//! The notice about an update, in the window's bottom right corner. Drawn by an overlay like
//! tooltips (tooltip.zig), but it takes the mouse: what's under it doesn't get it.

const std = @import("std");
const element = @import("element.zig");
const input = @import("input.zig");
const text = @import("text.zig");
const ui = @import("mu.zig");
const colors = @import("widgets.zig").colors;
const slots = @import("../slots.zig");
const watch = @import("../watch.zig");
const actions = @import("../actions.zig");
const updates = @import("../updates.zig");
const thread = @import("../thread.zig");

const Ui = thread.Ui;
const Bounds = element.Bounds;

pub fn start(on_ui: Ui) void {
    const slot = slots.get("window") orelse return;
    _ = watch.add(on_ui, .{ .selector = slot.selector, .add = .{ .element = element.any(Notice, &notice) }, .prepend = slot.place == .first });
    input.listen(.{ .mouse = &mouse });
}

const Button = enum {
    update,
    restart,
    close,

    fn label(b: Button) []const u8 {
        return switch (b) {
            .update => "Update",
            .restart => "Restart Discord",
            .close => "Later",
        };
    }
};

const margin = 20;
/// Clear of the message box and its buttons.
const margin_bottom = 84;
const pad = 16;
const button_h = 32;
const button_pad = 14;
const gap = 8;
const line_h = 18;

const Content = struct { line: []const u8, buttons: []const Button };

fn content(buf: []u8) ?Content {
    if (!updates.notice) return null;
    const v = updates.version();
    return switch (updates.state) {
        .available => .{ .line = std.fmt.bufPrint(buf, "Helicord {s} is available", .{v}) catch return null, .buttons = &.{ .close, .update } },
        .installing => .{ .line = std.fmt.bufPrint(buf, "Installing Helicord {s}...", .{v}) catch return null, .buttons = &.{} },
        .installed => .{ .line = std.fmt.bufPrint(buf, "Helicord {s} is installed. It loads when Discord restarts.", .{v}) catch return null, .buttons = &.{ .close, .restart } },
        .failed => .{ .line = "The update failed. Settings > Helicord > Updates says why.", .buttons = &.{.close} },
        .unknown, .checking, .current => null,
    };
}

const Notice = struct {
    base: element.Base = .{},
    hitbox: ?u64 = null,
    /// Where it was last put, in the window.
    box: Bounds = .{},
    buttons: [2]?struct { what: Button, at: Bounds } = @splat(null),

    pub fn size(_: *Notice) [2]f32 {
        if (thread.current()) |on_ui| updates.begin(on_ui);
        return .{ 0, 0 };
    }

    pub fn overlay(_: *Notice) bool {
        return true;
    }

    pub fn prepared(self: *Notice, window: *anyopaque) void {
        // Other windows have a root too.
        if (@intFromPtr(window) != input.knownWindow()) return;
        self.hitbox = null;
        self.buttons = @splat(null);
        var buf: [128]u8 = undefined;
        const c = content(&buf) orelse return;

        var row: f32 = 0;
        for (c.buttons) |b| row += buttonWidth(b) + gap;
        const w = @max(@ceil(text.strong.width(c.line)), row - gap) + 2 * pad;
        const h: f32 = 2 * pad + line_h + @as(f32, if (c.buttons.len > 0) 12 + button_h else 0);
        const all = self.base.bounds;
        self.box = .{ .x = @max(0, all.x + all.w - margin - w), .y = @max(0, all.y + all.h - margin_bottom - h), .w = w, .h = h };

        // From the right.
        var x = self.box.x + w - pad;
        var i = c.buttons.len;
        while (i > 0) {
            i -= 1;
            const bw = buttonWidth(c.buttons[i]);
            x -= bw;
            self.buttons[i] = .{ .what = c.buttons[i], .at = .{ .x = x, .y = self.box.y + h - pad - button_h, .w = bw, .h = button_h } };
            x -= gap;
        }
        self.hitbox = input.insertBlockingHitbox(window, .{ self.box.x, self.box.y, self.box.w, self.box.h });
    }

    pub fn draw(self: *Notice, p: *element.Painter) void {
        if (@intFromPtr(p.window) != input.knownWindow() or self.hitbox == null) return;
        var buf: [128]u8 = undefined;
        const c = content(&buf) orelse return;
        const b = self.relative(self.box);
        p.rect(b.x - 1, b.y - 1, b.w + 2, b.h + 2, ui.hsla(ui.rgb(63, 65, 71)), 9);
        p.rect(b.x, b.y, b.w, b.h, ui.hsla(colors.card), 8);
        text.strong.draw(p, b.x + pad, b.y + pad, c.line, ui.hsla(colors.text_));
        for (self.buttons) |maybe| {
            const it = maybe orelse continue;
            const r = self.relative(it.at);
            const over = contains(it.at, input.mouse);
            const color = if (it.what == .close)
                (if (over) colors.track else colors.card_hover)
            else
                (if (over) colors.blurple_hover else colors.blurple);
            p.rect(r.x, r.y, r.w, r.h, ui.hsla(color), 8);
            text.body.draw(p, r.x + button_pad, r.y + (button_h - line_h) / 2, it.what.label(), ui.hsla(colors.white));
        }
    }

    fn relative(self: *const Notice, b: Bounds) Bounds {
        return .{ .x = b.x - self.base.bounds.x, .y = b.y - self.base.bounds.y, .w = b.w, .h = b.h };
    }
};
var notice: Notice = .{};

fn buttonWidth(b: Button) f32 {
    return @ceil(text.body.width(b.label())) + 2 * button_pad;
}

fn contains(b: Bounds, at: [2]f32) bool {
    return at[0] >= b.x and at[0] < b.x + b.w and at[1] >= b.y and at[1] < b.y + b.h;
}

/// The button under the cursor, which the last drawing showed as such.
var over_was: ?Button = null;

fn mouse(on_ui: Ui, kind: input.Kind, at: [2]f32) bool {
    const id = notice.hitbox orelse return false;
    const over: ?Button = if (!input.hovered(id)) null else for (notice.buttons) |b| {
        if (b) |it| if (contains(it.at, at)) break it.what;
    } else null;
    defer over_was = over;
    if (kind == .down) if (over) |b| switch (b) {
        .update => updates.install(on_ui),
        .restart => actions.restart(),
        .close => updates.notice = false,
    };
    return over != over_was or (kind == .down and over != null);
}
