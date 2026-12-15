//! The Woycord settings panel: client info, actions, and the plugin list,
//! built with microui (ui.zig).
//!
//! The panel puts one GPUI hitbox over itself, and mouse input reaches
//! microui only while GPUI's hit test says the cursor is over it (input.zig);
//! otherwise microui sees the cursor far away. Each event runs microui
//! frames, and the window is redrawn when the drawing changed.

const std = @import("std");
const element = @import("element.zig");
const font = @import("font.zig");
const input = @import("input.zig");
const watch = @import("watch.zig");
const actions = @import("actions.zig");
const log = @import("log.zig");
const ui = @import("ui.zig");
const mu = ui.mu;

const muted = ui.rgb(181, 186, 193);
const card = ui.rgb(43, 45, 49);
const green = ui.rgb(35, 165, 90);
const off = ui.rgb(128, 132, 142);
const knob = ui.rgb(255, 255, 255);

pub const Plugin = struct {
    name: []const u8,
    description: []const u8,
    /// The watcher rules it adds; the toggle turns them on and off.
    rules: []watch.Rule,

    fn enabled(self: Plugin) bool {
        for (self.rules) |r| if (!r.enabled) return false;
        return true;
    }

    fn set(self: Plugin, on: bool) void {
        for (self.rules) |*r| r.enabled = on;
    }
};

/// Stand-ins until plugins exist: the core's own features (main.zig).
pub var plugins: []const Plugin = &.{};

pub var client_version: []const u8 = "?";
pub var discord_build: []const u8 = "?";

pub var panel: Panel = .{};

const width = 620;
/// The content's height in the last frame.
var height: c_int = 0;
var started = false;

pub const Panel = struct {
    base: element.Base = .{},

    pub fn size(_: *Panel) [2]f32 {
        if (!started) {
            started = true;
            ui.init();
            _ = settle();
        }
        return .{ width, @floatFromInt(height) };
    }

    pub fn prepared(self: *Panel, window: *anyopaque) void {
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
fn settle() bool {
    var changed = false;
    for (0..4) |_| {
        const drawn = ui.frame(build);
        const h = root.content_size.y;
        const grew = h != height;
        height = h;
        if (!drawn and !grew) break;
        changed = true;
    }
    return changed;
}

/// Our GPUI hitbox from the last prepaint.
var hitbox: ?u64 = null;
/// Whether microui saw the cursor on us in the last event.
var inside = false;

pub const listener: input.Listener = .{ .mouse = &mouse };

fn mouse(kind: input.Kind, at: [2]f32) bool {
    const now = if (hitbox) |id| input.hovered(id) else false;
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
    return settle();
}

/// The panel's container, for its content height.
var root: *mu.mu_Container = undefined;

fn build(c: *mu.mu_Context) void {
    // Inset by the padding, so the content starts at (0, 0).
    root = mu.mu_get_container(c, "woycord");
    const pad = c.style.*.padding;
    root.rect = .{ .x = -pad, .y = -pad, .w = width + 2 * pad, .h = height + 2 * pad };
    const opt = mu.MU_OPT_NOTITLE | mu.MU_OPT_NORESIZE | mu.MU_OPT_NOSCROLL | mu.MU_OPT_NOCLOSE | mu.MU_OPT_NOFRAME;
    if (mu.mu_begin_window_ex(c, "woycord", root.rect, opt) == 0) return;
    defer mu.mu_end_window(c);

    line(c, "Woycord", &font.large, c.style.*.colors[mu.MU_COLOR_TEXT]);
    var buf: [128]u8 = undefined;
    line(c, std.fmt.bufPrint(&buf, "Version {s} on Discord {s}", .{ client_version, discord_build }) catch "", &font.small, muted);
    space(c, 12);

    line(c, "Actions", &font.small, muted);
    const labels = [_][*:0]const u8{ "Restart Discord", "Open log", "Open plugins folder" };
    var widths: [labels.len]c_int = undefined;
    for (labels, &widths) |l, *w| w.* = @as(c_int, @intCast(font.small.width(std.mem.span(l)))) + 24;
    mu.mu_layout_row(c, labels.len, &widths, 28);
    for (labels, 0..) |l, i| {
        if (mu.mu_button_ex(c, l, 0, mu.MU_OPT_ALIGNCENTER) & mu.MU_RES_SUBMIT == 0) continue;
        log.info("panel: clicked {s}", .{l});
        switch (i) {
            0 => actions.restart(),
            1 => actions.openLog(),
            else => actions.openPlugins(),
        }
    }
    space(c, 16);

    line(c, "Plugins", &font.small, muted);
    for (plugins, 0..) |pl, i| pluginRow(c, pl, i);
}

/// A row with one line of text.
fn line(c: *mu.mu_Context, s: []const u8, f: *const font.Font, color: mu.mu_Color) void {
    mu.mu_layout_row(c, 1, &[_]c_int{-1}, f.lineHeight());
    const r = mu.mu_layout_next(c);
    ui.text(c, s, f, r.x, r.y, color);
}

/// Extra vertical space, on top of the spacing between rows.
fn space(c: *mu.mu_Context, h: c_int) void {
    mu.mu_layout_row(c, 1, &[_]c_int{-1}, h - c.style.*.spacing);
    _ = mu.mu_layout_next(c);
}

const row_h = 56;

fn pluginRow(c: *mu.mu_Context, pl: Plugin, i: usize) void {
    mu.mu_layout_row(c, 1, &[_]c_int{-1}, row_h);
    const r = mu.mu_layout_next(c);
    ui.roundRect(c, r, card, 8);
    ui.text(c, pl.name, &font.small, r.x + 16, r.y + 12, c.style.*.colors[mu.MU_COLOR_TEXT]);
    ui.text(c, pl.description, &font.small, r.x + 16, r.y + 30, muted);

    const t: mu.mu_Rect = .{ .x = r.x + r.w - 56, .y = r.y + (row_h - 24) / 2, .w = 40, .h = 24 };
    var key = i;
    const id = mu.mu_get_id(c, &key, @sizeOf(usize));
    mu.mu_update_control(c, id, t, 0);
    var on = pl.enabled();
    if (c.mouse_pressed == mu.MU_MOUSE_LEFT and c.focus == id) {
        on = !on;
        pl.set(on);
        log.info("panel: {s} {s}", .{ pl.name, if (on) "on" else "off" });
    }
    toggle(c, t, on, c.hover == id);
}

fn toggle(c: *mu.mu_Context, t: mu.mu_Rect, on: bool, hover: bool) void {
    var track = if (on) green else off;
    if (hover) track = .{ .r = track.r -| 20, .g = track.g -| 20, .b = track.b -| 20, .a = 255 };
    ui.roundRect(c, t, track, 12);
    const kx = if (on) t.x + t.w - 21 else t.x + 3;
    ui.roundRect(c, .{ .x = kx, .y = t.y + 3, .w = 18, .h = 18 }, knob, 9);
}
