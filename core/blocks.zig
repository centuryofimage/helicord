//! Small things Discord does that a plugin can stop: the unread badge on its
//! taskbar and tray icons, and pasting with the middle mouse button on Linux.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");

pub const Ask = fn (what: [:0]const u8) bool;

/// `icon(&out, state, _, _)`: the tray icon's picture for a state.
const Icon = fn (out: usize, state: usize, a2: usize, a3: usize) callconv(.c) usize;
/// `read_primary(&out, &client)`: what was last selected, in any app.
const ReadPrimary = fn (out: *align(1) u64, client: usize) callconv(.c) usize;

var ask: *const Ask = undefined;
var icon: *const Icon = undefined;
var read_primary: *const ReadPrimary = undefined;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, f: *const Ask) void {
    ask = f;
    if (b.badge.total.known()) hook.attach(at(b.badge.total.va), Total) catch
        log.info("blocks: could not hook badge.total, the taskbar's unread badge stays", .{});
    replace(b.badge.tray_icon, at, Icon, &icon, &onIcon, "badge.tray_icon, the tray icon's unread badge stays");
    replace(b.clipboard.read_primary, at, ReadPrimary, &read_primary, &onReadPrimary, "clipboard.read_primary, the middle mouse button pastes");
}

fn replace(entry: builds.Addr, at: *const fn (u64) usize, comptime F: type, original: **const F, ours: *const F, comptime what: []const u8) void {
    if (!entry.known()) return;
    const target = at(entry.va);
    original.* = @ptrFromInt(target);
    if (hook.replace(target, @ptrCast(ours))) |o| {
        original.* = @ptrFromInt(o);
    } else |_| log.info("blocks: could not hook " ++ what, .{});
}

/// `total(&counts)` adds up a Vec of (kind, count) and frees it. Without
/// elements that comes to nothing unread; what it frees goes by the capacity.
const Total = struct {
    pub const thread: hook.Thread = .any;

    pub fn enter(c: hook.Context) void {
        if (!ask("badge")) return;
        mem.forget();
        const len = c.arg(0) +% 16;
        if (mem.writable(len, 8)) @as(*align(1) usize, @ptrFromInt(len)).* = 0;
    }
};

const unread = 1;

fn onIcon(out: usize, state: usize, a2: usize, a3: usize) callconv(.c) usize {
    const hidden = @as(u8, @truncate(state)) == unread and ask("badge");
    return icon(out, if (hidden) 0 else state, a2, a3);
}

/// None, as the original writes it.
const nothing = std.math.maxInt(u64);

fn onReadPrimary(out: *align(1) u64, client: usize) callconv(.c) usize {
    if (!ask("primary_paste")) return read_primary(out, client);
    out.* = nothing;
    return @intFromPtr(out);
}

test "only what a plugin blocks" {
    const t = struct {
        var blocked: []const u8 = "";
        fn plugin(what: [:0]const u8) bool {
            return std.mem.eql(u8, what, blocked);
        }
        fn discordIcon(_: usize, state: usize, _: usize, _: usize) callconv(.c) usize {
            return state;
        }
        fn discordRead(out: *align(1) u64, _: usize) callconv(.c) usize {
            out.* = 7;
            return 0;
        }
    };
    ask = &t.plugin;
    icon = &t.discordIcon;
    read_primary = &t.discordRead;
    var out: u64 align(1) = 0;
    try std.testing.expectEqual(1, onIcon(0, 1, 0, 0));
    _ = onReadPrimary(&out, 0);
    try std.testing.expectEqual(7, out);
    t.blocked = "badge";
    try std.testing.expectEqual(0, onIcon(0, 1, 0, 0));
    try std.testing.expectEqual(2, onIcon(0, 2, 0, 0));
    t.blocked = "primary_paste";
    try std.testing.expectEqual(1, onIcon(0, 1, 0, 0));
    _ = onReadPrimary(&out, 0);
    try std.testing.expectEqual(nothing, out);
}
