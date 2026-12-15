//! The Woycord settings panel: client info, actions, and the plugin list.
//!
//! Layout is immediate-mode and deliberately simple: `build` walks the
//! content top to bottom with a cursor. It runs once with no painter to
//! measure the height GPUI should give us, then again to paint. While
//! painting it records where the clickable parts went (in window
//! coordinates). The panel puts one GPUI hitbox over itself, and events count
//! only while GPUI's hit test says the cursor is over it (input.zig).

const std = @import("std");
const element = @import("element.zig");
const font = @import("font.zig");
const input = @import("input.zig");
const watch = @import("watch.zig");
const actions = @import("actions.zig");
const log = @import("log.zig");

const Hsla = element.Hsla;

fn hsl(h: f32, s: f32, l: f32) Hsla {
    return .{ .h = h / 360.0, .s = s, .l = l, .a = 1 };
}

// Close to Discord's dark theme. Reading them from the theme comes later.
const text_color = hsl(0, 0, 0.95);
const muted = hsl(220, 0.05, 0.65);
const card = hsl(225, 0.07, 0.21);
const card_line = hsl(225, 0.07, 0.27);
const blurple = hsl(235, 0.86, 0.65);
const blurple_hover = hsl(235, 0.6, 0.57);
const green = hsl(139, 0.47, 0.44);
const off = hsl(220, 0.05, 0.42);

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

const width: f32 = 620;

pub const Panel = struct {
    base: element.Base = .{},
    height: f32 = 0,

    pub fn size(self: *Panel) [2]f32 {
        var ui: Ui = .{ .p = null };
        build(&ui);
        self.height = ui.y;
        return .{ width, self.height };
    }

    pub fn prepared(self: *Panel, window: *anyopaque) void {
        const b = self.base.bounds;
        hitbox = input.insertHitbox(window, .{ b.x, b.y, b.w, b.h });
    }

    pub fn draw(_: *Panel, p: *element.Painter) void {
        var ui: Ui = .{ .p = p };
        region_count = 0;
        build(&ui);
    }
};

const Action = union(enum) { restart, open_log, open_plugins, toggle: usize };
const Region = struct { x: f32, y: f32, w: f32, h: f32, action: Action };

/// Clickable parts from the last paint, in window coordinates.
var regions: [32]Region = undefined;
var region_count: usize = 0;
/// Our GPUI hitbox from the last prepaint. While GPUI says the cursor is
/// over it, the page is on screen and the regions are where we drew them.
var hitbox: ?u64 = null;

fn live() []const Region {
    const id = hitbox orelse return &.{};
    return if (input.hovered(id)) regions[0..region_count] else &.{};
}

/// Whether the press was on us, so a click needs both ends on the panel.
var pressed_here = false;

fn hit(r: Region, at: [2]f32) bool {
    return at[0] >= r.x and at[0] < r.x + r.w and at[1] >= r.y and at[1] < r.y + r.h;
}

pub const listener: input.Listener = .{ .press = &press, .click = &click, .move = &move };

fn press(_: [2]f32) void {
    pressed_here = live().len > 0;
}

/// A click with down and up both on the same part.
fn click(down: [2]f32, up: [2]f32) bool {
    if (!pressed_here) return false;
    pressed_here = false;
    for (live()) |r| {
        if (!hit(r, down) or !hit(r, up)) continue;
        log.info("panel: clicked {t}", .{r.action});
        switch (r.action) {
            .restart => actions.restart(),
            .open_log => actions.openLog(),
            .open_plugins => actions.openPlugins(),
            .toggle => |i| plugins[i].set(!plugins[i].enabled()),
        }
        return true;
    }
    return false;
}

/// The part under the cursor, as of the last move.
var hovered: ?usize = null;

fn move(at: [2]f32) bool {
    var now: ?usize = null;
    for (live(), 0..) |r, i| {
        if (hit(r, at)) now = i;
    }
    defer hovered = now;
    return now != hovered;
}

fn build(ui: *Ui) void {
    ui.text("Woycord", &font.large, text_color);
    ui.gap(4);
    var buf: [128]u8 = undefined;
    ui.text(std.fmt.bufPrint(&buf, "Version {s} on Discord {s}", .{ client_version, discord_build }) catch "", &font.small, muted);
    ui.gap(20);

    ui.text("Actions", &font.small, muted);
    ui.gap(8);
    var x: f32 = 0;
    x += ui.button(x, "Restart Discord", .restart) + 8;
    x += ui.button(x, "Open log", .open_log) + 8;
    x += ui.button(x, "Open plugins folder", .open_plugins) + 8;
    ui.y += button_h;
    ui.gap(24);

    ui.text("Plugins", &font.small, muted);
    ui.gap(8);
    for (plugins, 0..) |pl, i| ui.pluginRow(pl, i);
}

const button_h: f32 = 28;
const row_h: f32 = 56;

const Ui = struct {
    p: ?*element.Painter,
    y: f32 = 0,

    fn gap(ui: *Ui, h: f32) void {
        ui.y += h;
    }

    fn text(ui: *Ui, s: []const u8, f: *const font.Font, color: Hsla) void {
        if (ui.p) |p| p.text(0, ui.y, s, f, 1, color);
        ui.y += @floatFromInt(f.lineHeight());
    }

    /// Make a rectangle of the current paint clickable.
    fn clickable(ui: *Ui, x: f32, y: f32, w: f32, h: f32, action: Action) Region {
        const p = ui.p.?;
        const r: Region = .{ .x = p.origin.x + x, .y = p.origin.y + y, .w = w, .h = h, .action = action };
        if (region_count < regions.len) {
            regions[region_count] = r;
            region_count += 1;
        }
        return r;
    }

    /// A button at (x, y) on the current line; returns its width.
    fn button(ui: *Ui, x: f32, label: []const u8, action: Action) f32 {
        const f = &font.small;
        const w: f32 = @as(f32, @floatFromInt(f.width(label))) + 24;
        if (ui.p) |p| {
            const r = ui.clickable(x, ui.y, w, button_h, action);
            p.rect(x, ui.y, w, button_h, if (hit(r, input.mouse)) blurple_hover else blurple, 4);
            p.text(x + 12, ui.y + (button_h - @as(f32, @floatFromInt(f.lineHeight()))) / 2, label, f, 1, text_color);
        }
        return w;
    }

    fn pluginRow(ui: *Ui, pl: Plugin, i: usize) void {
        if (ui.p) |p| {
            p.rect(0, ui.y, width, row_h, card, 8);
            p.text(16, ui.y + 12, pl.name, &font.small, 1, text_color);
            p.text(16, ui.y + 30, pl.description, &font.small, 1, muted);
            const tx = width - 16 - 40;
            const ty = ui.y + (row_h - 24) / 2;
            _ = ui.clickable(tx, ty, 40, 24, .{ .toggle = i });
            toggle(p, tx, ty, pl.enabled());
        }
        ui.y += row_h;
        if (ui.p) |p| p.rect(0, ui.y, width, 1, card_line, 0);
        ui.y += 8;
    }
};

fn toggle(p: *element.Painter, x: f32, y: f32, on: bool) void {
    p.rect(x, y, 40, 24, if (on) green else off, 12);
    const knob_x = if (on) x + 40 - 21 else x + 3;
    p.rect(knob_x, y + 3, 18, 18, text_color, 9);
}
