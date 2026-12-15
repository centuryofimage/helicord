//! Mouse input for our elements, read from GPUI's `Window::dispatch_event`
//! (window, &PlatformInput, cx), which every OS input event goes through.
//!
//! We only watch, never consume: GPUI still handles every event. Elements
//! record where they drew their clickable parts while painting; a left click
//! (down and up) is matched against that. Something drawn on top of us, like
//! a popup, doesn't block our clicks, which is fine for a settings page.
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

pub fn start(b: *const builds.Build, at: *const fn (u64) usize) !void {
    tag_down = @intCast(b.gpui.input_mouse_down.value);
    tag_up = @intCast(b.gpui.input_mouse_up.value);
    tag_move = @intCast(b.gpui.input_mouse_move.value);
    refresh_fn = @ptrFromInt(at(b.gpui.window_refresh.va));
    try hook.attach(at(b.gpui.dispatch_event.va), Hooks);
}

fn readPos(event: usize, off: usize) [2]f32 {
    const p: *align(4) const [2]f32 = @ptrFromInt(event + off);
    return p.*;
}

const Hooks = struct {
    pub fn enter(c: hook.Context) void {
        const event = c.arg(1);
        const tag = @as(*const u32, @ptrFromInt(event)).*;
        var changed = false;
        if (tag == tag_move) {
            mouse = readPos(event, pos_move);
            for (listeners[0..listener_count]) |l| {
                if (l.move) |f| changed = f(mouse) or changed;
            }
        } else if (tag == tag_down or tag == tag_up) {
            if (@as(*const u8, @ptrFromInt(event + button_off)).* != button_left) return;
            const at = readPos(event, pos_button);
            mouse = at;
            if (tag == tag_down) {
                down_at = at;
            } else if (down_at) |d| {
                down_at = null;
                for (listeners[0..listener_count]) |l| {
                    if (l.click) |f| changed = f(d, at) or changed;
                }
            }
        }
        // Before GPUI handles the event, so not while it draws.
        if (changed) refresh_fn(c.arg(0));
    }
};
