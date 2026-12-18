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
//! `PlatformInput` in Discord's fork (tools/live/probes/input-tags.js): a u32 tag at
//! +0, MouseMove's position at +4, MouseDown and MouseUp's position at +8 and
//! button at +0x18. Positions are logical pixels in window coordinates, the
//! same space paint bounds are in. Tags come from the build file, since a new
//! variant shifts them; the field layout is the compiler's and changes only
//! with GPUI's event structs.

const std = @import("std");
const views = @import("views.zig");
const os = @import("os");
const builds = @import("../builds.zig");
const hook = @import("../hook.zig");
const log = @import("../log.zig");
const mem = @import("../mem.zig");
const offsets = @import("../offsets.zig");
const inspect = @import("inspect.zig");
const thread = @import("../thread.zig");

const Ui = thread.Ui;

const pos_move = 4;
const pos_button = 8;
const button_off = 0x18;
/// MouseDownEvent.modifiers: control, alt, shift, platform, function.
const control_off = 0x19;
const shift_off = 0x1b;
/// MouseButton is niche-packed around Navigate(Back | Forward) = 0, 1.
const button_left = 2;

var tag_down: u32 = 0;
var tag_up: u32 = 0;
var tag_move: u32 = 0;
var tag_key: u32 = 0;

/// Last cursor position, logical pixels in the window.
pub var mouse: [2]f32 = .{ -1, -1 };

/// When a button that isn't the left one last went down (os.now).
pub var other_pressed: u64 = 0;

/// Left button down and up, and moves.
pub const Kind = enum { move, down, up };

/// What our elements get told. Returns true if what it draws changed, and
/// then the window is redrawn (`Window::refresh`, which also skips GPUI's
/// view caches; without it a settings page stays as it was).
pub const Listener = struct {
    mouse: *const fn (on_ui: Ui, kind: Kind, at: [2]f32) bool,
    /// A key press. `taken` says ours used it, and then Discord doesn't see it.
    key: ?*const fn (on_ui: Ui, k: Key) KeyResult = null,
    /// The left button went down, and Discord doesn't know yet. A position
    /// (window coordinates) takes it: Discord gets a press there instead.
    press: ?*const fn (on_ui: Ui) ?[2]f32 = null,
    /// The views it draws in. Without them a change redraws the whole window,
    /// which costs Discord as much as drawing everything anew.
    seen: ?*views.Seen = null,
};
pub const KeyResult = struct { taken: bool = false, changed: bool = false };

pub const Key = struct {
    /// GPUI's name: "a", "backspace", "enter", "escape", "left".
    name: []const u8,
    /// What the press types, if anything.
    text: []const u8,
    control: bool,
    alt: bool,
};

/// KeyDownEvent after the tag: key String (cap, ptr, len), key_char
/// Option<String>, modifiers.
const key_name = 8;
const key_text = 0x20;
const key_mods = 0x38;

fn keyPressed(on_ui: Ui, event: usize) void {
    const words: [*]usize = @ptrFromInt(event);
    const name = words[key_name / 8 ..][0..3];
    const typed = words[key_text / 8 ..][0..3];
    // None is a capacity no String has (above isize::MAX).
    const has_text = typed[0] <= std.math.maxInt(isize) and typed[2] <= 16;
    if (name[2] == 0 or name[2] > 32) return;
    const m: [*]const u8 = @ptrFromInt(event + key_mods);
    const k: Key = .{
        .name = @as([*]const u8, @ptrFromInt(name[1]))[0..name[2]],
        .text = if (has_text) @as([*]const u8, @ptrFromInt(typed[1]))[0..typed[2]] else "",
        .control = m[0] != 0,
        .alt = m[1] != 0,
    };
    var taken = false;
    for (listeners[0..listener_count]) |l| {
        const r = (l.key orelse continue)(on_ui, k);
        taken = taken or r.taken;
        if (r.changed) changedIn(l);
    }
    if (!taken) return;
    // Cut both strings to nothing rather than dropping the event: GPUI still
    // frees them by their capacity, and no binding matches an empty key.
    name[2] = 0;
    if (has_text) typed[2] = 0;
}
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
/// `HitboxBehavior::BlockMouse`: nothing under us is hovered or clicked.
const behavior_block = 1;

var insert_hitbox_fn: *const fn (out: *Hitbox, window: *anyopaque, bounds: *const [4]f32, behavior: u8) callconv(.c) *Hitbox = undefined;
var hit_test_off: usize = 0;
var hit_test: offsets.Check = .{ .entry = "gpui.mouse_hit_test", .without = "nothing of ours reacts to the mouse" };
var tags: offsets.Check = .{ .entry = "gpui.input_mouse_move", .without = "the Helicord page won't respond", .misses = 500 };
var window: usize = 0;

/// Redraw the window. Not while GPUI draws. Timers and gateway events call
/// this long after the last input event, so check that the window we know is
/// still one: its text system is the one every window shares.
pub fn redraw(_: Ui) void {
    const w = if (window != 0) window else @intFromPtr(@import("text.zig").window orelse return);
    if (@import("text.zig").isWindow(w)) refresh_fn(w);
}

pub fn knownWindow() usize {
    return if (window != 0) window else @intFromPtr(@import("text.zig").window orelse return 0);
}

pub fn adopt(_: Ui, w: usize) void {
    window = w;
}

/// For a window known to be open, before our text has met it.
pub fn refreshNow(_: Ui) void {
    if (window != 0) refresh_fn(window);
}

/// For one window, between frames.
pub fn refresh(_: Ui, w: usize) void {
    refresh_fn(w);
}

/// Put a hitbox over `bounds` (window coordinates). Only during prepaint.
pub fn insertHitbox(w: *anyopaque, bounds: [4]f32) u64 {
    return insert(w, bounds, behavior_normal);
}

/// One that keeps the mouse from what's under it.
pub fn insertBlockingHitbox(w: *anyopaque, bounds: [4]f32) u64 {
    return insert(w, bounds, behavior_block);
}

fn insert(w: *anyopaque, bounds: [4]f32, behavior: u8) u64 {
    var out: Hitbox = undefined;
    _ = insert_hitbox_fn(&out, w, &bounds, behavior);
    return out.id;
}

/// Whether GPUI's hit test at the cursor includes hitbox `id`, as
/// `HitboxId::is_hovered` reads `Window.mouse_hit_test`: a SmallVec of ids
/// (64 bytes inline, then the length; past 8, pointer and length in the
/// data), then hover_hitbox_count, the ids that count as hovered.
pub fn hovered(id: u64) bool {
    return std.mem.indexOfScalar(u64, hoveredIds(), id) != null;
}

/// Every hitbox under the cursor.
pub fn hoveredIds() []const u64 {
    if (window == 0 or hit_test.wrong()) return &.{};
    const t = window + hit_test_off;
    const words = mem.read([10]usize, t) orelse return &.{};
    const cap = words[8];
    const count = words[9];
    const at: usize, const len = if (cap <= 8) .{ t, cap } else .{ words[0], words[1] };
    const right = count <= len and len <= 4096 and (count == 0 or mem.readable(at, count * 8));
    // All zeros fits too, so that doesn't settle it.
    if (!right or count > 0) hit_test.saw(right);
    if (!right or count == 0) return &.{};
    return @as([*]const u64, @ptrFromInt(at))[0..count];
}

pub fn start(b: *const builds.Build, at: *const fn (u64) usize) !void {
    tag_down = @intCast(b.gpui.input_mouse_down.value);
    tag_up = @intCast(b.gpui.input_mouse_up.value);
    tag_move = @intCast(b.gpui.input_mouse_move.value);
    tag_key = @intCast(b.gpui.input_key_down.value);
    refresh_fn = @ptrFromInt(at(b.gpui.window_refresh.va));
    insert_hitbox_fn = @ptrFromInt(at(b.gpui.insert_hitbox.va));
    hit_test_off = @intCast(b.gpui.mouse_hit_test.value);
    try hook.attach(at(b.gpui.dispatch_event.va), Hooks);
}

fn readPos(event: usize, off: usize) [2]f32 {
    const p: *align(4) const [2]f32 = @ptrFromInt(event + off);
    return p.*;
}

/// The event being dispatched, read on entry (dispatch_event
/// doesn't nest for mouse events).
var current: struct { kind: ?Kind = null, at: [2]f32 = .{ 0, 0 }, inspect: bool = false, changed: bool = false, cx: usize = 0 } = .{};

/// What listener `l` draws changed: its views if it knows them, else the window.
fn changedIn(l: Listener) void {
    if (l.seen) |s| if (views.redrawIn(current.cx, s)) return;
    current.changed = true;
}

const Hooks = struct {
    pub const thread: hook.Thread = .ui;

    pub fn enter(on_ui: Ui, c: hook.Context) void {
        window = c.arg(0);
        const event = c.arg(1);
        const tag = @as(*const u32, @ptrFromInt(event)).*;
        current = .{ .cx = c.arg(2) };
        tags.saw(tag == tag_move);
        if (tag == tag_key) {
            keyPressed(on_ui, event);
        } else if (tag == tag_move) {
            current = .{ .kind = .move, .at = readPos(event, pos_move), .cx = c.arg(2) };
        } else if (tag == tag_down or tag == tag_up) {
            if (@as(*const u8, @ptrFromInt(event + button_off)).* != button_left) {
                if (tag == tag_down) other_pressed = os.now();
                return;
            }
            current = .{ .kind = if (tag == tag_down) .down else .up, .at = readPos(event, pos_button), .cx = c.arg(2) };
            if (tag == tag_down) {
                const m: [*]const u8 = @ptrFromInt(event);
                current.inspect = m[control_off] != 0 and m[shift_off] != 0;
                for (listeners[0..listener_count]) |l| if ((l.press orelse continue)(on_ui)) |instead| {
                    const p: *align(4) [2]f32 = @ptrFromInt(event + pos_button);
                    p.* = instead;
                    break;
                };
            }
        }
    }

    pub fn leave(on_ui: Ui, _: hook.Context) void {
        const e = current;
        current = .{};
        const kind = e.kind orelse {
            if (e.changed) refresh_fn(window);
            return;
        };
        mouse = e.at;
        inspect.poll(e.at);
        current.cx = e.cx;
        for (listeners[0..listener_count]) |l| if (l.mouse(on_ui, kind, e.at)) changedIn(l);
        const changed = current.changed or (e.inspect and inspect.arm()) or e.changed;
        current = .{};
        // The event is handled and no frame is being drawn.
        if (changed) refresh_fn(window);
    }
};
