//! Links you click, with plugins asked whether Discord may skip its "Leaving
//! Discord" dialog.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");

/// `trusted_domain(&client, url, url_len) -> bool`: one of Discord's own sites,
/// or in the list "Trust links from now on" adds to. It has no side effects.
const Trusted = fn (client: usize, url: usize, url_len: usize) callconv(.c) usize;
pub const Ask = fn (url: []const u8) bool;

var trusted: *const Trusted = undefined;
var ask: *const Ask = undefined;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, f: *const Ask) void {
    if (!b.links.trusted_domain.known()) return;
    ask = f;
    const target = at(b.links.trusted_domain.va);
    trusted = @ptrFromInt(target);
    if (hook.replace(target, @ptrCast(&onTrusted))) |original| {
        trusted = @ptrFromInt(original);
    } else |_| log.info("links: could not hook links.trusted_domain, Discord asks about links as usual", .{});
}

const longest = 1 << 16;

fn onTrusted(client: usize, url: usize, url_len: usize) callconv(.c) usize {
    mem.forget();
    if (url_len != 0 and url_len <= longest and mem.readable(url, url_len) and ask(@as([*]const u8, @ptrFromInt(url))[0..url_len])) return 1;
    return trusted(client, url, url_len);
}

test "asks plugins, then Discord" {
    const t = struct {
        fn discord(_: usize, _: usize, _: usize) callconv(.c) usize {
            return 0;
        }
        fn plugin(url: []const u8) bool {
            return std.mem.eql(u8, url, "a.example");
        }
    };
    trusted = &t.discord;
    ask = &t.plugin;
    try std.testing.expectEqual(1, onTrusted(0, @intFromPtr("a.example"), 9));
    try std.testing.expectEqual(0, onTrusted(0, @intFromPtr("b.example"), 9));
    try std.testing.expectEqual(0, onTrusted(0, 1, 0));
}
