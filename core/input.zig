//! Mouse input for our elements, read from GPUI's `Window::dispatch_event`
//! (window, &PlatformInput, cx), which every OS input event goes through.
//!
//! We only watch, never consume: GPUI still handles every event. Elements
//! put a GPUI hitbox over themselves in prepaint (`insertHitbox`) and ask
//! `hovered` before acting: GPUI's own hit test, so an element that isn't on
//! screen, or has something drawn over it, gets nothing. Cached views replay
//! their hitboxes with the same ids, so this holds while GPUI skips our paint.
//! Events are read on entry and handled on return, because dispatch_event
//! updates the hit test for the new position while it runs.
//!
//! `PlatformInput` in Discord's fork (tools/live/input-tags.js): a u32 tag at
//! +0, MouseMove's position at +4, MouseDown and MouseUp's position at +8 and
//! button at +0x18. Positions are logical pixels in window coordinates, the
//! same space paint bounds are in. Tags come from the build file, since a new
//! variant shifts them; the field layout is the compiler's and changes only
//! with GPUI's event structs.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");

const pos_move = 4;
const pos_button = 8;
const button_off = 0x18;
/// MouseButton is niche-packed around Navigate(Back | Forward) = 0, 1.
const button_left = 2;

var tag_down: u32 = 0;
var tag_up: u32 = 0;
var tag_move: u32 = 0;

/// Last cursor position, logical pixels in the window.
pub var mouse: [2]f32 = .{ -1, -1 };
/// Where the left button went down, while it's down.
var down_at: ?[2]f32 = null;

/// What our elements get told. Each returns true if what it draws changed,
/// and then the window is redrawn (`Window::refresh`, which also skips GPUI's
/// view caches; without it a settings page stays as it was).
pub const Listener = struct {
    /// The left button went down.
    press: ?*const fn (at: [2]f32) void = null,
    /// A left click: where it went down, where it came up.
    click: ?*const fn (down: [2]f32, up: [2]f32) bool = null,
    /// The cursor moved (for hover).
    move: ?*const fn (at: [2]f32) bool = null,
};
var listeners: [8]Listener = undefined;
var listener_count: usize = 0;

pub fn listen(l: Listener) void {
    if (listener_count < listeners.len) {
        listeners[listener_count] = l;
        listener_count += 1;
    }
}

var refresh_fn: *const fn (window: usize) callconv(.c) void = undefined;

/// GPUI's `Hitbox` (48 bytes, as upstream).
const Hitbox = extern struct {
    id: u64,
    bounds: [4]f32,
    content_mask: [4]f32,
    behavior: u8,
    pad: [7]u8 = undefined,
};
/// `HitboxBehavior::Normal`: doesn't block what's under us.
const behavior_normal = 0;

var insert_hitbox_fn: *const fn (out: *Hitbox, window: *anyopaque, bounds: *const [4]f32, behavior: u8) callconv(.c) *Hitbox = undefined;
var hit_test_off: usize = 0;
var window: usize = 0;

/// Put a hitbox over `bounds` (window coordinates). Only during prepaint.
pub fn insertHitbox(w: *anyopaque, bounds: [4]f32) u64 {
    var out: Hitbox = undefined;
    _ = insert_hitbox_fn(&out, w, &bounds, behavior_normal);
    return out.id;
}

/// Whether GPUI's hit test at the cursor includes hitbox `id`, as
/// `HitboxId::is_hovered` reads `Window.mouse_hit_test`: a SmallVec of ids
/// (64 bytes inline, then the length; past 8, pointer and length in the
/// data), then hover_hitbox_count, the ids that count as hovered.
pub fn hovered(id: u64) bool {
    if (window == 0) return false;
    const t = window + hit_test_off;
    const cap = @as(*const usize, @ptrFromInt(t + 0x40)).*;
    const count = @as(*const usize, @ptrFromInt(t + 0x48)).*;
    const ids: [*]const u64 = if (cap <= 8) @ptrFromInt(t) else @as(*const [*]const u64, @ptrFromInt(t)).*;
    for (ids[0..count]) |h| if (h == id) return true;
    return false;
}

pub fn start(b: *const builds.Build, at: *const fn (u64) usize) !void {
    tag_down = @intCast(b.gpui.input_mouse_down.value);
    tag_up = @intCast(b.gpui.input_mouse_up.value);
    tag_move = @intCast(b.gpui.input_mouse_move.value);
    refresh_fn = @ptrFromInt(at(b.gpui.window_refresh.va));
    insert_hitbox_fn = @ptrFromInt(at(b.gpui.insert_hitbox.va));
    hit_test_off = @intCast(b.gpui.mouse_hit_test.value);
    try hook.attach(at(b.gpui.dispatch_event.va), Hooks);
}

fn readPos(event: usize, off: usize) [2]f32 {
    const p: *align(4) const [2]f32 = @ptrFromInt(event + off);
    return p.*;
}

const Kind = enum { none, move, down, up };

/// The event being dispatched, read on entry (UI thread only; dispatch_event
/// doesn't nest for mouse events).
var current: struct { kind: Kind = .none, at: [2]f32 = .{ 0, 0 } } = .{};

const Hooks = struct {
    pub fn enter(c: hook.Context) void {
        window = c.arg(0);
        const event = c.arg(1);
        const tag = @as(*const u32, @ptrFromInt(event)).*;
        current = .{};
        if (tag == tag_move) {
            current = .{ .kind = .move, .at = readPos(event, pos_move) };
        } else if (tag == tag_down or tag == tag_up) {
            if (@as(*const u8, @ptrFromInt(event + button_off)).* != button_left) return;
            current = .{ .kind = if (tag == tag_down) .down else .up, .at = readPos(event, pos_button) };
        }
    }

    pub fn leave(_: hook.Context) void {
        const e = current;
        current = .{};
        if (e.kind == .none) return;
        mouse = e.at;
        var changed = false;
        switch (e.kind) {
            .none => {},
            .move => for (listeners[0..listener_count]) |l| {
                if (l.move) |f| changed = f(e.at) or changed;
            },
            .down => {
                down_at = e.at;
                for (listeners[0..listener_count]) |l| {
                    if (l.press) |f| f(e.at);
                }
            },
            .up => if (down_at) |d| {
                down_at = null;
                for (listeners[0..listener_count]) |l| {
                    if (l.click) |f| changed = f(d, e.at) or changed;
                }
            },
        }
        // The event is handled and no frame is being drawn.
        if (changed) refresh_fn(window);
    }
};
