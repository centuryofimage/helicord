//! Which thread code runs on, checked by the compiler where it can be.
//!
//! Most of our state belongs to Discord's UI thread and has no locks. A `Ui`
//! is proof of being on it: functions that touch that state take one, and
//! nothing else hands them out but `enter`, which checks. So code on a
//! worker thread has none to pass, and calling such a function from there
//! doesn't compile.
//!
//! - A hook says which thread it runs on (hook.zig); only `.ui` ones get a Ui.
//! - Timers and events arrive through the message window (ui_thread.zig),
//!   which passes one on.
//! - A plugin is C to us, so the API table checks on every call instead
//!   (plugins.zig).
//!
//! Don't keep a Ui in a global: that's the one way around this.

const std = @import("std");
const builtin = @import("builtin");
const log = @import("log.zig");

/// A pointer, since anybody could write `.{}` for an empty struct.
pub const Ui = *const opaque {};

const Id = std.Thread.Id;
const nobody: Id = 0;
var owner: std.atomic.Value(Id) = .init(nobody);

fn token() Ui {
    return @ptrCast(&owner);
}

/// While the core starts, Discord's own code hasn't run and nothing of ours
/// is hooked, so the thread doing that may touch everything. Ends with `started`.
pub fn starting() Ui {
    owner.store(std.Thread.getCurrentId(), .monotonic);
    return token();
}

/// From here on the UI thread is whichever thread enters first: the one
/// Discord lays its window out on.
pub fn started() void {
    owner.store(nobody, .monotonic);
}

/// For code that should be on the UI thread: a Ui, or null and a line in the
/// log if it isn't after all.
pub fn enter(comptime what: []const u8) ?Ui {
    const me = std.Thread.getCurrentId();
    const was = owner.cmpxchgStrong(nobody, me, .monotonic, .monotonic) orelse {
        log.info("ui thread: {d}, from {s}", .{ me, what });
        return token();
    };
    if (was == me) return token();
    const Once = struct {
        var logged: std.atomic.Value(bool) = .init(false);
        const name = what; // a flag for each `what`
    };
    if (!Once.logged.swap(true, .monotonic)) log.info("ui thread: {s} ran on thread {d} instead, skipped", .{ Once.name, me });
    return null;
}

/// A Ui if this is the UI thread. Any thread may ask.
pub fn current() ?Ui {
    return if (owner.load(.monotonic) == std.Thread.getCurrentId()) token() else null;
}

/// Tests run on one thread.
pub fn forTest() Ui {
    if (!builtin.is_test) @compileError("only for tests");
    return starting();
}

test "only the first thread gets in" {
    defer started();
    started();
    try std.testing.expectEqual(null, current());
    try std.testing.expect(enter("test") != null);
    try std.testing.expect(current() != null);
    const Other = struct {
        var got_in = true;
        fn run() void {
            got_in = enter("test") != null or current() != null;
        }
    };
    const t = try std.Thread.spawn(.{}, Other.run, .{});
    t.join();
    try std.testing.expect(!Other.got_in);
}
