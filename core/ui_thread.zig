//! Running code on Discord's UI thread, between events rather than inside a
//! frame: plugin event callbacks and timers. os.Loop gets us called there.

const std = @import("std");
const os = @import("os");
const hook = @import("hook.zig");
const log = @import("log.zig");
const thread = @import("thread.zig");

const Ui = thread.Ui;

var loop: os.Loop = undefined;
/// Set once `loop` is, so `post` can use it from any thread.
var ready: std.atomic.Value(bool) = .init(false);
var tried = false;
/// Called after each `post`, on the UI thread.
var on_post: ?*const fn (Ui) void = null;

pub fn init(posted: *const fn (Ui) void) void {
    on_post = posted;
}

/// Open the loop, which calls us on the thread that opens it. Cheap after the
/// first call.
pub fn ensure(_: Ui) void {
    if (tried) return;
    tried = true;
    loop = os.Loop.open(woken, rang) orelse {
        log.info("ui thread: no way to be called between events; plugin events and timers are off", .{});
        return;
    };
    ready.store(true, .release);
    // Anything queued before there was a loop.
    post();
}

/// Where the loop needs a hook to call us (builds.zig, `loop`). Discord has
/// other threads with such a loop; `turn` knows its own.
pub const Turn = struct {
    pub const thread: hook.Thread = .any;
    pub fn enter(_: hook.Context) void {
        if (os.Loop.needs_turns and ready.load(.acquire)) loop.turn();
    }
};

/// Close the loop and drop its timers. Also from a timer.
pub fn stop(_: Ui) void {
    if (ready.swap(false, .acq_rel)) loop.close();
    tried = true;
}

/// Ask for `on_post` to run on the UI thread. Any thread.
pub fn post() void {
    if (ready.load(.acquire)) loop.wake();
}

const TimerFn = *const fn (on_ui: Ui, ctx: usize, user: ?*anyopaque) void;
const Timer = struct { run: ?TimerFn = null, ctx: usize = 0, user: ?*anyopaque = null };
var timers: [64]Timer = @splat(.{});

/// Run `f` once after `ms`. False when there's no room.
pub fn after(_: Ui, ms: u32, ctx: usize, user: ?*anyopaque, f: TimerFn) bool {
    if (!ready.load(.acquire)) return false;
    for (&timers, 1..) |*t, id| {
        if (t.run != null) continue;
        if (!loop.timer(id, ms)) return false;
        t.* = .{ .run = f, .ctx = ctx, .user = user };
        return true;
    }
    return false;
}

fn woken() void {
    if (on_post) |f| f(thread.enter("ui_thread.post") orelse return);
}

fn rang(id: usize) void {
    if (id == 0 or id > timers.len) return;
    const t = timers[id - 1];
    timers[id - 1] = .{};
    if (t.run) |f| f(thread.enter("ui_thread.after") orelse return, t.ctx, t.user);
}
