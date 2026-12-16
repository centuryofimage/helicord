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
    place: Place,
};

/// Where ours go: after Discord's children, before them, or off the right
/// edge, where they take no room. The last is for lines whose parts GPUI lays
/// out itself, which stack anything added to them. `itself` is for parts that
/// plugins can only hide.
pub const Place = enum { last, first, beside, itself };

const names = @typeInfo(@FieldType(builds.Build, "slots")).@"struct".field_names;

var table: [names.len]?Slot = @splat(null);
var steps: [names.len][16]watch.Step = undefined;

pub fn init(b: *const builds.Build) void {
    inline for (names, 0..) |name, i| {
        const s = @field(b.slots, name);
        if (std.meta.stringToEnum(Place, s.at)) |place| {
            if (watch.Selector.parseRuntime(s.selector, &steps[i])) |sel| {
                table[i] = .{ .selector = sel, .place = place };
            } else log.info("slots: {s}: bad selector \"{s}\", slot off", .{ name, s.selector });
        } else log.info("slots: {s}: at = \"{s}\" is not first, last, beside or itself, slot off", .{ name, s.at });
    }
}

/// The slot by name, or null if this build has no working selector for it.
pub fn get(name: []const u8) ?Slot {
    inline for (names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return table[i];
    return null;
}

test "every slot in the shipped build files parses" {
    for (&builds.known) |*k| {
        if (k.build.missing("slots") != null) continue;
        inline for (names) |name| {
            const s = @field(k.build.slots, name);
            var buf: [16]watch.Step = undefined;
            try std.testing.expect(watch.Selector.parseRuntime(s.selector, &buf) != null);
            try std.testing.expect(std.meta.stringToEnum(Place, s.at) != null);
        }
    }
}
