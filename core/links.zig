//! Links you click: plugins are asked whether Discord may skip its "Leaving
//! Discord" dialog, and can open a link themselves.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");

/// `trusted_domain(&client, url, url_len) -> bool`: one of Discord's own sites,
/// or in the list "Trust links from now on" adds to. It has no side effects.
const Trusted = fn (client: usize, url: usize, url_len: usize) callconv(.c) usize;
pub const Ask = fn (url: []const u8) bool;

/// `may_open(url, url_len) -> bool`: whether a link's scheme may go to the
/// system. Asked right before opening one, for every link.
const MayOpen = fn (url: usize, url_len: usize) callconv(.c) usize;

var trusted: *const Trusted = undefined;
var ask: *const Ask = undefined;
var may_open: *const MayOpen = undefined;
var opened: *const Ask = undefined;

pub const Plugins = struct {
    trusts: *const Ask,
    /// Whether a plugin opened the link, so that Discord doesn't have to.
    opens: *const Ask,
};

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, p: Plugins) void {
    ask = p.trusts;
    opened = p.opens;
    if (b.links.may_open.known()) {
        const target = at(b.links.may_open.va);
        may_open = @ptrFromInt(target);
        if (hook.replace(target, @ptrCast(&onMayOpen))) |original| {
            may_open = @ptrFromInt(original);
        } else |_| log.info("links: could not hook links.may_open, plugins can't open links", .{});
    }
    if (!b.links.trusted_domain.known()) return;
    const target = at(b.links.trusted_domain.va);
    trusted = @ptrFromInt(target);
    if (hook.replace(target, @ptrCast(&onTrusted))) |original| {
        trusted = @ptrFromInt(original);
    } else |_| log.info("links: could not hook links.trusted_domain, Discord asks about links as usual", .{});
}

const longest = 1 << 16;

fn onTrusted(client: usize, url: usize, url_len: usize) callconv(.c) usize {
    mem.forget();
    if (ask(read(url, url_len) orelse return trusted(client, url, url_len))) return 1;
    return trusted(client, url, url_len);
}

/// For a link that a plugin opened, the answer is no: there's nothing left to do.
fn onMayOpen(url: usize, url_len: usize) callconv(.c) usize {
    mem.forget();
    const may = may_open(url, url_len);
    if (@as(u8, @truncate(may)) == 0) return may;
    return if (opened(read(url, url_len) orelse return may)) 0 else may;
}

fn read(url: usize, url_len: usize) ?[]const u8 {
    if (url_len == 0 or url_len > longest or !mem.readable(url, url_len)) return null;
    return @as([*]const u8, @ptrFromInt(url))[0..url_len];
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

test "a link a plugin opened isn't opened again" {
    const t = struct {
        fn discord(_: usize, url_len: usize) callconv(.c) usize {
            return @intFromBool(url_len != 3);
        }
        fn plugin(url: []const u8) bool {
            return std.mem.eql(u8, url, "a.example");
        }
        fn never(_: []const u8) bool {
            unreachable;
        }
    };
    may_open = &t.discord;
    opened = &t.plugin;
    try std.testing.expectEqual(0, onMayOpen(@intFromPtr("a.example"), 9));
    try std.testing.expectEqual(1, onMayOpen(@intFromPtr("b.example"), 9));
    opened = &t.never;
    try std.testing.expectEqual(0, onMayOpen(@intFromPtr("bad"), 3));
}
