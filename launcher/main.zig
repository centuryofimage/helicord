//! helicord-launcher: starts Discord Phoenix with helicord loaded.
//!
//! Point a shortcut at this exe instead of Discord's. It finds Discord,
//! compares its identity (build_id.zig) with the build files, and on a match
//! starts it with the core loaded; otherwise, or if
//! loading fails, Discord starts unmodified, and a message says so when that's
//! because no build file matches. Arguments are passed through, and what
//! happened goes to launcher.log next to this exe.
//!
//! On Windows the installer also puts a copy of this exe in the place of the client,
//! phoenix-<version>\Discord.exe, so that Discord's own starter runs it. That copy starts the
//! client beside it, Discord.original.exe, in the same way.
//!
//! With HELICORD_WAIT_PID set, it first waits for that process to exit: the
//! core's "Restart Discord" button starts the launcher that way.
//!
//! Dev mode: with HELICORD_DEV set, Discord shares this process's stdout and
//! stderr (Rust panics, and the core's log lines), the launcher's own log
//! lines go to stderr too, and it waits for Discord to exit and reports how.
//! Discord's own logging takes DISCORD_DESKTOP_LOG (a filter like RUST_LOG)
//! and DISCORD_DESKTOP_LOG_DIR from the environment.
//!
//! The core and the build files are found next to this exe (builds/ beside it or
//! one level up, which covers both an installed copy and zig-out/bin).
//!
//! Where Discord is and how the core gets into it is per system: windows.zig
//! and linux.zig, with the same functions.

const std = @import("std");
const builtin = @import("builtin");
const build_id = @import("build_id");
const os = @import("os");
const version = @import("version").string;
const Io = std.Io;
const Dir = std.Io.Dir;

const platform = switch (builtin.os.tag) {
    .windows => @import("windows.zig"),
    .linux => @import("linux.zig"),
    else => @compileError("helicord-launcher: not ported to this system"),
};

pub const Discord = struct {
    exe: []const u8,
    /// Where it expects to be started.
    folder: []const u8,
    /// Null where only the exe itself knows.
    version: ?[]const u8,
};

var log_file: ?Io.File = null;
var log_io: Io = undefined;
var log_end: u64 = 0;
pub var dev = false;

pub fn log(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    if (dev) std.debug.print("launcher {s}", .{line});
    const f = log_file orelse return;
    f.writePositionalAll(log_io, line, log_end) catch return;
    log_end += line.len;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    log_io = io;

    dev = init.environ_map.get("HELICORD_DEV") != null;
    const beside = try std.process.executableDirPathAlloc(io, gpa);
    const stand_in_home = platform.standInHome(gpa);
    const here = stand_in_home orelse beside;
    openLog(io, gpa, here) catch {};
    defer if (log_file) |f| f.close(io);

    // "Restart Discord" on the Helicord page starts us and then exits.
    if (init.environ_map.get("HELICORD_WAIT_PID")) |pid| {
        if (std.fmt.parseInt(u32, pid, 10)) |n| platform.waitForPid(io, n) else |_| {}
        _ = init.environ_map.swapRemove("HELICORD_WAIT_PID");
    }

    const discord = (if (comptime builtin.os.tag == .windows)
        (if (stand_in_home != null) platform.clientIn(io, gpa, beside) else platform.find(io, gpa, init.environ_map, here))
    else
        platform.find(io, gpa, init.environ_map, here)) catch |err| return log("Discord not found: {t}", .{err});
    const id, const matched = identify(io, gpa, here, discord.exe);
    const core = if (matched) try std.fs.path.join(gpa, &.{ here, platform.core_name }) else null;
    var child = try platform.launch(init, discord, core);
    if (child.loaded) warnAgain(io, gpa, here);
    // After Discord is on its way, so nobody has to answer to get it.
    // Without our folder there's nothing to say: someone deleted it, and nothing could remember the answer.
    if (!matched and log_file != null) if (id) |i|
        sayUnsupported(io, gpa, here, discord.version, i) catch |err| log("could not show the message: {t}", .{err});
    if (dev) child.waitForExit();
}

/// Whether there's a build file for this exe, and a line about it in the log.
fn identify(io: Io, gpa: std.mem.Allocator, here: []const u8, exe: []const u8) struct { ?build_id.Identity, bool } {
    var head: [4096]u8 = undefined;
    const bytes = Dir.cwd().readFile(io, exe, &head) catch &.{};
    const id = build_id.fromHeaders(bytes) orelse {
        log("{s}: could not read its headers, starting Discord without helicord", .{exe});
        return .{ null, false };
    };
    if (findBuild(io, gpa, here, id)) |b| {
        log("helicord {s}, {s}: build {s} matched", .{ version, exe, b.versionStr() });
        return .{ id, true };
    }
    log("{s}: no build file matches ({f}), starting Discord without helicord", .{ exe, id });
    return .{ id, false };
}

/// There once someone chose "Don't show again". Discord updates often, so it counts for every
/// unsupported version until Helicord has loaded again: after that, losing it is news.
const dont_warn = "dont-warn.txt";

fn warnAgain(io: Io, gpa: std.mem.Allocator, here: []const u8) void {
    const path = std.fs.path.join(gpa, &.{ here, dont_warn }) catch return;
    Dir.cwd().deleteFile(io, path) catch |err| if (err != error.FileNotFound) log("could not delete {s}: {t}", .{ dont_warn, err });
}

fn sayUnsupported(io: Io, gpa: std.mem.Allocator, here: []const u8, version_: ?[]const u8, id: build_id.Identity) !void {
    const discord = version_ orelse try std.fmt.allocPrint(gpa, "{f}", .{id});
    const path = try std.fs.path.join(gpa, &.{ here, dont_warn });
    if (Dir.cwd().access(io, path, .{})) |_| return else |_| {}
    const answer = try os.ask(io, gpa, .{
        .title = "Helicord",
        .heading = if (version_) |v| try std.fmt.allocPrint(gpa, "Helicord doesn't support Discord {s} yet", .{v}) else "Helicord doesn't support this version of Discord yet",
        .text = "Discord will run without it until you install a version of Helicord that does.",
        .other = "Don't show again",
    });
    if (answer == .other) try Dir.cwd().writeFile(io, .{ .sub_path = path, .data = discord });
}

fn openLog(io: Io, gpa: std.mem.Allocator, here: []const u8) !void {
    const path = try std.fs.path.join(gpa, &.{ here, "launcher.log" });
    const f = try Dir.cwd().createFile(io, path, .{ .truncate = false });
    log_end = try f.length(io);
    // Keep the log from growing without bound: start over past 1 MB.
    if (log_end > 1 << 20) {
        try f.setLength(io, 0);
        log_end = 0;
    }
    log_file = f;
}

fn findBuild(io: Io, gpa: std.mem.Allocator, here: []const u8, id: build_id.Identity) ?build_id.Build {
    for ([_][]const u8{ "builds", "../builds" }) |sub| {
        const path = std.fs.path.join(gpa, &.{ here, sub }) catch return null;
        var dir = Dir.cwd().openDir(io, path, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
            var head: [4096]u8 = undefined;
            // [build] comes first in every build file, so a prefix is enough.
            const text = dir.readFile(io, entry.name, &head) catch continue;
            const b = build_id.parseBuild(text) orelse continue;
            if (b.id.eql(id)) return b;
        }
    }
    return null;
}

test {
    _ = build_id;
    _ = platform;
}
