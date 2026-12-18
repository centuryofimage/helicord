//! Redrawing only the views a plugin has elements in.
//!
//! GPUI keeps what a view drew and paints it again while the view hasn't
//! changed. `Window::refresh` throws all of that away, so an animation that
//! calls it draws the whole window at every step. Discord's own call
//! `App::notify` with the view they're in, and so do we: while GPUI lays out,
//! note the view each plugin is asked for elements in, and notify those.
//! The Helicord page does the same from inside the mouse and key events that
//! change it (`redrawIn`): redrawing the whole window there made Discord use
//! three times the CPU while the cursor moved over the plugin cards.

const std = @import("std");
const builds = @import("../builds.zig");
const input = @import("input.zig");
const mem = @import("../mem.zig");
const offsets = @import("../offsets.zig");
const thread = @import("../thread.zig");

const Ui = thread.Ui;

/// GPUI's EntityId, a slotmap key. Rust puts the version first, as it's the
/// one that can't be 0, and passes the two in that order. A live one is odd.
const View = extern struct { version: u32, index: u32 };

/// The views one plugin was asked for elements in since its last redraw.
pub const Seen = struct {
    views: [32]View = undefined,
    len: u8 = 0,
    /// More than fit.
    many: bool = false,

    fn add(s: *Seen, v: View) void {
        for (s.views[0..s.len]) |old| if (std.meta.eql(old, v)) return;
        if (s.len == s.views.len) {
            s.many = true;
            return;
        }
        s.views[s.len] = v;
        s.len += 1;
    }
};

var notify_fn: ?*const fn (app: usize, version: u32, index: u32) callconv(.c) void = null;
var stack_field: usize = 0;
var stack_check: offsets.Check = .{ .entry = "gpui.view_stack", .without = "plugins' redraws draw the whole window" };
/// The one App, and whether its borrow flag is where we think.
var app: usize = 0;
var flag_check: offsets.Check = .{ .entry = "(App's borrow flag)", .without = "plugins' redraws draw the whole window" };

pub fn init(b: *const builds.Build, at: *const fn (u64) usize) void {
    notify_fn = @ptrFromInt(at(b.gpui.app_notify.va));
    stack_field = @intCast(b.gpui.view_stack.value);
}

/// Called during layout, when GPUI has the App borrowed.
pub fn setApp(cx: *anyopaque) void {
    if (app == @intFromPtr(cx)) return;
    app = @intFromPtr(cx);
    flag_check.saw(borrowFlag() == -1);
}

/// The App is in a RefCell, whose flag comes before what it holds.
fn borrowFlag() ?isize {
    return mem.read(isize, app -% @sizeOf(isize));
}

/// The view being laid out in `window` may show something of this plugin's.
pub fn note(seen: *Seen, window: usize) void {
    if (seen.many or stack_check.wrong()) return;
    const view = current(window);
    stack_check.saw(view != null);
    if (view) |v| seen.add(v) else seen.many = true;
}

/// The last of `Window.rendered_entity_stack`, a Vec (capacity, pointer, length).
fn current(window: usize) ?View {
    const v = mem.read([3]usize, window +% stack_field) orelse return null;
    if (v[2] == 0 or v[2] > v[0] or v[2] > 4096) return null;
    const view = mem.read(View, v[1] +% (v[2] - 1) * @sizeOf(View)) orelse return null;
    return if (view.version & 1 == 1) view else null;
}

/// Between frames. Nothing happens if none of the plugin's places are on
/// screen: what isn't there is laid out anew when it comes back.
pub fn redraw(on_ui: Ui, seen: *Seen) void {
    const views = seen.*;
    seen.* = .{};
    const notify = notify_fn orelse return input.redraw(on_ui);
    // Inside one of Discord's own updates, notify would change the App under it.
    const free = app != 0 and !flag_check.wrong() and borrowFlag() == 0;
    if (views.many or stack_check.wrong() or !free) return input.redraw(on_ui);
    for (views.views[0..views.len]) |v| notify(app, v.version, v.index);
}

/// In an event that `cx` is dispatching, as Discord's own handlers notify
/// with the App they're handed. False when only the whole window will do.
pub fn redrawIn(cx: usize, seen: *Seen) bool {
    const views = seen.*;
    const notify = notify_fn orelse return false;
    // The App we know from layout: anything else isn't one.
    if (views.many or views.len == 0 or stack_check.wrong() or cx == 0 or cx != app) return false;
    seen.* = .{};
    for (views.views[0..views.len]) |v| notify(cx, v.version, v.index);
    return true;
}

test "views are noted once, and too many means all" {
    var ids: [40]View = undefined;
    for (&ids, 0..) |*v, i| v.* = .{ .index = @intCast(i), .version = 1 };
    var window: [4]usize = .{ 0, ids.len, @intFromPtr(&ids), 1 };
    stack_field = 8;
    defer stack_field = 0;
    defer stack_check = .{ .entry = "", .without = "" };
    var s: Seen = .{};
    note(&s, @intFromPtr(&window));
    note(&s, @intFromPtr(&window));
    try std.testing.expectEqual(1, s.len);
    for (2..ids.len + 1) |n| {
        window[3] = n;
        note(&s, @intFromPtr(&window));
    }
    try std.testing.expect(s.many);
    ids[0].version = 2;
    window[3] = 1;
    try std.testing.expectEqual(null, current(@intFromPtr(&window)));
}
