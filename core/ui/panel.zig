//! The Helicord settings panel: hosts microui (mu.zig) inside a GPUI element
//! and feeds it input. What's on it is in pages.zig.
//!
//! The panel puts one GPUI hitbox over itself, and mouse input reaches
//! microui only while GPUI's hit test says the cursor is over it (input.zig);
//! otherwise microui sees the cursor far away. Each event runs microui
//! frames, and the window is redrawn when the drawing changed.

const std = @import("std");
const element = @import("element.zig");
const input = @import("input.zig");
const views = @import("views.zig");
const ui = @import("mu.zig");
const w = @import("widgets.zig");
const pages = @import("pages.zig");
const thread = @import("../thread.zig");
const mu = ui.mu;
const Ui = thread.Ui;

pub var panel: Panel = .{};

pub const width = 660;
/// The content's height in the last frame.
var height: c_int = 0;
var started = false;

pub const Panel = struct {
    base: element.Base = .{},

    pub fn size(_: *Panel) [2]f32 {
        if (!started) {
            started = true;
            ui.init();
            if (thread.enter("panel.size")) |on_ui| _ = settle(on_ui);
        }
        return .{ width, @floatFromInt(height) };
    }

    pub fn prepared(self: *Panel, window: *anyopaque) void {
        views.note(&seen, @intFromPtr(window));
        const b = self.base.bounds;
        hitbox = input.insertHitbox(window, .{ b.x, b.y, b.w, b.h });
    }

    pub fn draw(_: *Panel, p: *element.Painter) void {
        ui.paint(p);
    }
};

/// Runs frames until the drawing and the height stop changing (microui
/// takes a frame to see which container is under the cursor). True if the
/// drawing changed.
pub fn settle(on_ui: Ui) bool {
    var changed = false;
    settling = true;
    defer settling = false;
    for (0..4) |_| {
        stale = false;
        const drawn = ui.frame(on_ui, build);
        const h = root.content_size.y;
        const grew = h != height;
        height = h;
        if (!drawn and !grew and !stale) break;
        changed = true;
    }
    return changed;
}

/// In `settle`, where a button's action may call `refresh`. microui can't
/// start a frame inside another.
var settling = false;
/// `refresh` was called during this frame, so it needs one more.
var stale = false;

/// For a change that no event brought. The caller redraws the window.
pub fn refresh(on_ui: Ui) void {
    stale = true;
    if (started and !settling) _ = settle(on_ui);
}

/// Our GPUI hitbox from the last prepaint.
var hitbox: ?u64 = null;
/// Whether microui saw the cursor on us in the last event.
var inside = false;

pub const listener: input.Listener = .{ .mouse = &mouse, .key = &key, .seen = &seen };

/// The view the panel is in: Discord's settings page.
var seen: views.Seen = .{};

fn mouse(on_ui: Ui, kind: input.Kind, at: [2]f32) bool {
    const now = if (hitbox) |id| input.hovered(id) else false;
    // A press outside the panel ends typing, so later keys are Discord's.
    if (kind == .down and !now) w.focused = null;
    // Nothing for us: the cursor is elsewhere and was, and no button is held.
    if (!now and !inside and ui.ctx.mouse_down == 0) return false;
    inside = now;
    const b = panel.base.bounds;
    const x: c_int = if (now) @intFromFloat(at[0] - b.x) else -0x100000;
    const y: c_int = if (now) @intFromFloat(at[1] - b.y) else -0x100000;
    switch (kind) {
        .move => mu.mu_input_mousemove(&ui.ctx, x, y),
        .down => if (now) mu.mu_input_mousedown(&ui.ctx, x, y, mu.MU_MOUSE_LEFT) else return false,
        .up => mu.mu_input_mouseup(&ui.ctx, x, y, mu.MU_MOUSE_LEFT),
    }
    return settle(on_ui);
}

fn key(on_ui: Ui, k: input.Key) input.KeyResult {
    const use = w.typeKey(k.name, k.text, k.control, k.alt);
    if (use.edited) pages.edited(on_ui);
    return .{ .taken = use.taken, .changed = use.edited and settle(on_ui) };
}

/// The panel's container, for its content height.
var root: *mu.mu_Container = undefined;

fn build(on_ui: Ui, c: *mu.mu_Context) void {
    // Inset by the padding, so the content starts at (0, 0).
    root = mu.mu_get_container(c, "helicord");
    const pad = c.style.*.padding;
    root.rect = .{ .x = -pad, .y = -pad, .w = width + 2 * pad, .h = height + 2 * pad };
    const opt = mu.MU_OPT_NOTITLE | mu.MU_OPT_NORESIZE | mu.MU_OPT_NOSCROLL | mu.MU_OPT_NOCLOSE | mu.MU_OPT_NOFRAME;
    if (mu.mu_begin_window_ex(c, "helicord", root.rect, opt) == 0) return;
    defer mu.mu_end_window(c);
    pages.build(on_ui, c);
}
