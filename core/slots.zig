//! Slots: named places in Discord's UI where the core and plugins add
//! elements, such as "user_area". Each is a watcher selector in the build file
//! (`[slots.<name>]`), so when an update renames an element id the fix goes in
//! the build file and plugins that use the slot keep working.

const std = @import("std");
const builds = @import("builds.zig");
const watch = @import("watch.zig");
const log = @import("log.zig");

pub const Slot = struct {
    selector: watch.Selector,
    /// Ours go before Discord's children instead of after.
    first: bool,
};

const names = @typeInfo(@FieldType(builds.Build, "slots")).@"struct".field_names;

var table: [names.len]?Slot = @splat(null);
var steps: [names.len][16]watch.Step = undefined;

pub fn init(b: *const builds.Build) void {
    inline for (names, 0..) |name, i| {
        const s = @field(b.slots, name);
        const first = std.mem.eql(u8, s.at, "first");
        if (!first and !std.mem.eql(u8, s.at, "last")) {
            log.info("slots: {s}: at = \"{s}\" is not first or last, slot off", .{ name, s.at });
        } else if (watch.Selector.parseRuntime(s.selector, &steps[i])) |sel| {
            table[i] = .{ .selector = sel, .first = first };
        } else {
            log.info("slots: {s}: bad selector \"{s}\", slot off", .{ name, s.selector });
        }
    }
}

/// The slot by name, or null if this build has no working selector for it.
pub fn get(name: []const u8) ?Slot {
    inline for (names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return table[i];
    return null;
}

test "every slot in the shipped build files parses" {
    for (&builds.known) |*b| {
        inline for (names) |name| {
            const s = @field(b.slots, name);
            var buf: [16]watch.Step = undefined;
            try std.testing.expect(watch.Selector.parseRuntime(s.selector, &buf) != null);
            try std.testing.expect(std.mem.eql(u8, s.at, "first") or std.mem.eql(u8, s.at, "last"));
        }
    }
}
