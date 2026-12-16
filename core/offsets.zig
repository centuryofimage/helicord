//! Checks on struct offsets from the build file, made while Discord runs.
//!
//! A wrong address crashes or does nothing, and that gets noticed. A wrong
//! offset reads some other field: the feature quietly stops working, or calls
//! Discord's code with nonsense. So whoever reads through an offset tells its
//! `Check` whether what it found looks right, and the log says once which
//! build file entry to look at.

const std = @import("std");
const log = @import("log.zig");

pub const Check = struct {
    /// The build file entries it's about.
    entry: []const u8,
    /// What stops working without them.
    without: []const u8,
    /// Misses in a row, with nothing right before them, that mean it's wrong.
    /// More than 1 where a miss is normal now and then.
    misses: u32 = 1,

    missed: std.atomic.Value(u32) = .init(0),
    state: std.atomic.Value(State) = .init(.unknown),

    const State = enum(u8) { unknown, right, wrong };

    /// Any thread. Cheap once it's known.
    pub fn saw(c: *Check, looks_right: bool) void {
        if (c.state.load(.monotonic) != .unknown) return;
        if (!looks_right and c.missed.fetchAdd(1, .monotonic) + 1 < c.misses) return;
        const now: State = if (looks_right) .right else .wrong;
        // Only whoever settles it logs it.
        if (c.state.cmpxchgStrong(.unknown, now, .monotonic, .monotonic) != null) return;
        if (looks_right) {
            log.info("offsets: {s} ok", .{c.entry});
        } else {
            log.info("offsets: {s} wrong for this build, {s}", .{ c.entry, c.without });
        }
    }

    pub fn wrong(c: *const Check) bool {
        return c.state.load(.monotonic) == .wrong;
    }
};

test "wrong only after enough misses and nothing right" {
    var c: Check = .{ .entry = "a.b", .without = "nothing", .misses = 3 };
    c.saw(false);
    c.saw(false);
    try std.testing.expect(!c.wrong());
    c.saw(false);
    try std.testing.expect(c.wrong());

    var d: Check = .{ .entry = "a.b", .without = "nothing", .misses = 2 };
    d.saw(false);
    d.saw(true);
    d.saw(false);
    d.saw(false);
    try std.testing.expect(!d.wrong());
}
