//! setup.zig for the window (gui/main.cpp), through gui/setup.h. Every call
//! stands alone: it reads the paths, does one thing and frees everything.

const std = @import("std");
const builtin = @import("builtin");
const setup = @import("setup.zig");

/// wxWidgets brings WinMain and the C runtime its entry point; this keeps Zig
/// from adding its own.
pub const WinMainCRTStartup = {};
/// The same on Linux, where the C runtime has it.
pub const _start = {};

const Text = [512]u8;

/// heli_state in gui/setup.h.
const State = extern struct {
    discord: [64]u8,
    discord_supported: c_int,
    installed: [64]u8,
    is_installed: c_int,
    damaged: c_int,
    displaced: c_int,
    available: [64]u8,
    compare: c_int,
    can_update: c_int,
};

const Action = enum(c_int) { install, uninstall, purge, check, update, launch };

const Call = struct {
    arena: std.heap.ArenaAllocator,
    threaded: std.Io.Threaded,

    fn init(c: *Call) void {
        c.arena = .init(std.heap.smp_allocator);
        c.threaded = .init(std.heap.smp_allocator, .{});
    }

    fn deinit(c: *Call) void {
        c.threaded.deinit();
        c.arena.deinit();
    }

    fn open(c: *Call) !setup.Setup {
        const gpa = c.arena.allocator();
        const io = c.threaded.io();
        const env = try gpa.create(std.process.Environ.Map);
        env.* = try (std.process.Environ{ .block = if (builtin.os.tag == .windows)
            .global
        else
            .{ .slice = std.mem.span(@as([*:null]const ?[*:0]const u8, @ptrCast(std.c.environ))) } }).createMap(gpa);
        return .{ .gpa = gpa, .io = io, .paths = try .fromEnv(gpa, io, env), .env = env };
    }
};

fn put(dest: []u8, text: []const u8) void {
    var n = @min(text.len, dest.len - 1);
    // Don't cut a character in half.
    while (n < text.len and n > 0 and text[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(dest[0..n], text[0..n]);
    dest[n] = 0;
}

fn report(message: *Text, s: *const setup.Setup, err: anyerror) c_int {
    if (err == error.Failed) put(message, s.message) else put(message, @errorName(err));
    return 0;
}

export fn heli_get_state(out: *State, message: *Text) c_int {
    var call: Call = undefined;
    call.init();
    defer call.deinit();
    out.* = std.mem.zeroes(State);
    message[0] = 0;
    var s = call.open() catch |err| {
        put(message, @errorName(err));
        return 0;
    };
    const st = s.status() catch |err| return report(message, &s, err);
    if (st.phoenix.len > 0) {
        put(&out.discord, st.phoenix[0].version);
        out.discord_supported = @intFromBool(st.phoenix[0].supported);
    }
    if (st.installed) |v| {
        out.is_installed = 1;
        put(&out.installed, v);
        out.damaged = @intCast(st.damaged);
        out.displaced = @intFromBool(st.displaced);
    }
    if (st.payload) |p| {
        put(&out.available, p.manifest.version);
        const ours = std.SemanticVersion.parse(p.manifest.version) catch unreachable;
        out.compare = if (std.SemanticVersion.parse(st.installed orelse "")) |have| switch (ours.order(have)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        } else |_| 1;
    }
    out.can_update = @intFromBool(s.paths.update_source != null);
    return 1;
}

/// 1 when it worked; for `check`, 2 when there's a newer version.
export fn heli_run(action: Action, message: *Text) c_int {
    var call: Call = undefined;
    call.init();
    defer call.deinit();
    message[0] = 0;
    var s = call.open() catch |err| {
        put(message, @errorName(err));
        return 0;
    };
    var code: c_int = 1;
    (switch (action) {
        .install => s.install(),
        .uninstall => s.uninstall(false),
        .purge => s.uninstall(true),
        .check => if (s.check()) |a| {
            if (a.newer) code = 2;
        } else |err| err,
        .update => if (s.update()) |_| {} else |err| err,
        .launch => s.launch(),
    }) catch |err| return report(message, &s, err);
    put(message, s.message);
    return code;
}
