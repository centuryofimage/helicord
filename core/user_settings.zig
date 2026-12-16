//! Discord's bool user settings, read and written the way its own settings
//! switches do (docs/settings.md, "Reading and writing user settings by
//! kind"): one getter and one setter over a one-byte kind.
//!
//! Both need Discord's `Arc<Client>`. The core takes it from the first call
//! to the state-read helper, which gets `&Arc<Client>` as its second
//! argument, and keeps one strong reference so it stays valid.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");
const offsets = @import("offsets.zig");
const rust = @import("rust.zig");
const thread = @import("thread.zig");

const Guard = extern struct { words: [4]usize };

var state_read: *const fn (out: *Guard, client: *const usize, location: *const rust.Location) callconv(.c) *Guard = undefined;
var guard_drop: *const fn (guard: *Guard) callconv(.c) void = undefined;
var get_bool: *const fn (settings: usize, kind: u8) callconv(.c) u8 = undefined;
/// Result<(), Error>: the first i32 is -1 for Ok.
const SetResult = extern struct { tag: i32, rest: [0x7c]u8 align(4) };
var set_bool: *const fn (out: *SetResult, client: *const usize, kind: u8, value: u8) callconv(.c) *SetResult = undefined;
var settings_field: usize = 0;
var own_user_field: usize = 0;
var own_id: u64 = 0;
var own_user_check: offsets.Check = .{ .entry = "user_settings.own_user", .without = "plugins don't know who you are", .misses = 20 };

/// The `Arc<Client>`: a pointer to its ArcInner, as Discord passes it. Set
/// once, from whichever thread reads the state first.
var client: std.atomic.Value(usize) = .init(0);

/// Names plugins use, and their kinds on this build (`user_settings.kinds`).
var kinds: *const builds.Names = undefined;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize) hook.Error!void {
    const u = b.user_settings;
    state_read = @ptrFromInt(at(u.state_read.va));
    guard_drop = @ptrFromInt(at(u.guard_drop.va));
    get_bool = @ptrFromInt(at(u.get_bool.va));
    set_bool = @ptrFromInt(at(u.set_bool.va));
    settings_field = @intCast(u.settings_field.value);
    own_user_field = @intCast(u.own_user.value);
    kinds = &b.user_settings.kinds;
    try hook.attach(at(u.state_read.va), Capture);
}

const Capture = struct {
    pub const thread: hook.Thread = .any;

    pub fn enter(c: hook.Context) void {
        if (client.load(.monotonic) != 0) return;
        const arc = mem.read(usize, c.arg(1)) orelse return;
        if (client.cmpxchgStrong(0, arc, .release, .monotonic) != null) return;
        // Keep it alive: one more strong count (ArcInner starts with it). The
        // caller holds one until this returns.
        const strong: *std.atomic.Value(usize) = @ptrFromInt(arc);
        _ = strong.fetchAdd(1, .monotonic);
        log.info("user settings: have the client", .{});
    }
};

/// Hand the client, and our reference to it, to another core.
pub fn release(_: thread.Ui) usize {
    return client.swap(0, .acquire);
}

pub fn adopt(_: thread.Ui, arc: usize) void {
    client.store(arc, .release);
}

pub fn kindOf(name: []const u8) ?u8 {
    const k = kinds.get(name) orelse return null;
    return std.math.cast(u8, k);
}

/// The setting's value, or null before the client is known.
pub fn get(_: thread.Ui, kind: u8) ?bool {
    if (client.load(.acquire) == 0) return null;
    var g: Guard = undefined;
    _ = state_read(&g, &client.raw, &rust.location);
    defer guard_drop(&g);
    return get_bool(g.words[0] + settings_field, kind) != 0;
}

/// The logged-in user, or 0 before that's known.
pub fn ownId(_: thread.Ui) u64 {
    if (own_id != 0 or client.load(.acquire) == 0) return own_id;
    var g: Guard = undefined;
    _ = state_read(&g, &client.raw, &rust.location);
    defer guard_drop(&g);
    own_id = readOwnId(g.words[0] + own_user_field) orelse 0;
    own_user_check.saw(own_id != 0);
    return own_id;
}

fn readOwnId(field: usize) ?u64 {
    const shared = mem.read(usize, field) orelse return null;
    // Option<u64>: 1 is Some. The range is that of Discord ids.
    const user = mem.read([2]u64, shared +% 0x10) orelse return null;
    return if (user[0] == 1 and user[1] > 1 << 50 and user[1] < 1 << 61) user[1] else null;
}

/// After a login, which may be another account's.
pub fn forgetOwnId(_: thread.Ui) void {
    own_id = 0;
}

/// Change it, as the settings switch does.
pub fn set(_: thread.Ui, kind: u8, value: bool) bool {
    if (client.load(.acquire) == 0) return false;
    var r: SetResult = undefined;
    _ = set_bool(&r, &client.raw, kind, @intFromBool(value));
    if (r.tag != -1) {
        // The error is leaked rather than dropped: we don't know its type.
        log.info("user settings: setting kind {d} failed ({d})", .{ kind, r.tag });
        return false;
    }
    return true;
}
