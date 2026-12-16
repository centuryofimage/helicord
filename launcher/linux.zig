//! Linux: start Discord with the core in LD_PRELOAD. The dynamic loader runs
//! the core's constructor on the main thread before any of Discord's own code,
//! the same point `woycord_init` runs at on Windows.
//!
//! Everything Discord starts would inherit LD_PRELOAD: its crash handler and
//! codec helpers, and the browser when a link is clicked. So the core puts the
//! variable back first thing, to what WOYCORD_LD_PRELOAD says it was.

const std = @import("std");
const root = @import("root");
const log = root.log;
const Io = std.Io;
const Dir = std.Io.Dir;
const Map = std.process.Environ.Map;

pub const core_name = "libwoycord.so";

const exe_name = "discord-phoenix";

/// WOYCORD_DISCORD if it's set, either the exe or the folder that has
/// bin/discord-phoenix; otherwise `discord-phoenix` on the PATH.
pub fn find(io: Io, gpa: std.mem.Allocator, env: *const Map) !root.Discord {
    if (env.get("WOYCORD_DISCORD")) |given| {
        return at(io, gpa, try std.fs.path.join(gpa, &.{ given, "bin", exe_name })) catch at(io, gpa, given);
    }
    var dirs = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", ':');
    while (dirs.next()) |dir|
        return at(io, gpa, try std.fs.path.join(gpa, &.{ dir, exe_name })) catch continue;
    return error.FileNotFound;
}

/// Links followed, since Discord looks for its libraries beside the real file.
fn at(io: Io, gpa: std.mem.Allocator, path: []const u8) !root.Discord {
    const exe = try Dir.cwd().realPathFileAlloc(io, path, gpa);
    if ((try Dir.cwd().statFile(io, exe, .{})).kind != .file) return error.FileNotFound;
    return .{ .exe = exe, .folder = std.fs.path.dirname(exe).?, .version = null };
}

/// Start Discord, passing our own arguments through. With `core`, load that
/// into it.
pub fn launch(init: std.process.Init, discord: root.Discord, core: ?[]const u8) !Child {
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    const argv = try gpa.alloc([]const u8, @max(args.len, 1));
    argv[0] = discord.exe;
    for (argv[1..], args[@min(args.len, 1)..]) |*to, from| to.* = from;

    var env = try init.environ_map.clone(gpa);
    if (core) |path| {
        if (preload(init.io, gpa, &env, path)) {
            log("starting Discord with {s}", .{path});
        } else |err| log("woycord not loaded ({t}: {s}), starting Discord without it", .{ err, path });
    }
    return .{ .io = init.io, .process = try std.process.spawn(init.io, .{ .argv = argv, .environ_map = &env }) };
}

fn preload(io: Io, gpa: std.mem.Allocator, env: *Map, path: []const u8) !void {
    // The loader only warns on stderr about a file that isn't there.
    try Dir.cwd().access(io, path, .{});
    // Both separate the paths in LD_PRELOAD, and there's no way to escape them.
    if (std.mem.findAny(u8, path, " :") != null) return error.SpaceOrColonInPath;
    const before = env.get("LD_PRELOAD") orelse "";
    try env.put("WOYCORD_LD_PRELOAD", before);
    try env.put("LD_PRELOAD", if (before.len == 0) path else try std.fmt.allocPrint(gpa, "{s}:{s}", .{ path, env.get("WOYCORD_LD_PRELOAD").? }));
}

/// Wait up to 30 s for `pid` to exit.
pub fn waitForPid(io: Io, pid: u32) void {
    var buf: [32]u8 = undefined;
    const proc = std.fmt.bufPrint(&buf, "/proc/{d}", .{pid}) catch unreachable;
    for (0..300) |_| {
        Dir.cwd().access(io, proc, .{}) catch return;
        io.sleep(.fromMilliseconds(100), .awake) catch return;
    }
    log("process {d} still running after 30 s, starting anyway", .{pid});
}

pub const Child = struct {
    io: Io,
    process: std.process.Child,

    /// Dev mode: stay attached until Discord exits, then say how.
    pub fn waitForExit(c: *Child) void {
        log("dev mode: waiting for Discord to exit", .{});
        const term = c.process.wait(c.io) catch |err| return log("could not wait for Discord: {t}", .{err});
        switch (term) {
            .exited => |code| log("Discord exited with code {d}", .{code}),
            .signal => |s| log("Discord was ended by signal {t}", .{s}),
            else => log("Discord ended: {t}", .{term}),
        }
    }
};
