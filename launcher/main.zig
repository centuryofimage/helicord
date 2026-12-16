//! woycord-launcher: starts Discord Phoenix with woycord loaded.
//!
//! Point a shortcut at this exe instead of Discord.exe. It picks the newest
//! %LOCALAPPDATA%\Discord\phoenix-<version>\Discord.exe and compares its
//! identity (build_id.zig) with the build files. On a match it starts Discord
//! with the core loaded (how is per platform: windows.zig); otherwise, or if
//! loading fails, Discord starts unmodified, and a message says so when that's
//! because no build file matches. Arguments are passed through, and what
//! happened goes to launcher.log next to this exe.
//!
//! With WOYCORD_WAIT_PID set, it first waits for that process to exit: the
//! core's "Restart Discord" button starts the launcher that way.
//!
//! Dev mode: with WOYCORD_DEV set, Discord shares this process's stdout and
//! stderr (Rust panics, and the core's log lines), the launcher's own log
//! lines go to stderr too, and it waits for Discord to exit and reports how.
//! Discord's own logging takes DISCORD_DESKTOP_LOG (a filter like RUST_LOG)
//! and DISCORD_DESKTOP_LOG_DIR from the environment.
//!
//! woycord.dll and the build files are found next to this exe (builds\ beside
//! it or one level up, which covers both %APPDATA%\woycord and zig-out\bin).
//!
//! Only Windows exists so far. Other platforms add a file with the same
//! `launch` and their own install location and identity check.

const std = @import("std");
const builtin = @import("builtin");
const build_id = @import("build_id");
const os = @import("os");
const version = @import("version").string;
const Io = std.Io;
const Dir = std.Io.Dir;

const platform = switch (builtin.os.tag) {
    .windows => @import("windows.zig"),
    else => @compileError("woycord-launcher: only Windows so far"),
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

    dev = init.environ_map.get("WOYCORD_DEV") != null;
    const here = try std.process.executableDirPathAlloc(io, gpa);
    openLog(io, gpa, here) catch {};
    defer if (log_file) |f| f.close(io);

    // "Restart Discord" on the Woycord page starts us and then exits.
    if (init.environ_map.get("WOYCORD_WAIT_PID")) |pid| {
        if (std.fmt.parseInt(u32, pid, 10)) |n| platform.waitForPid(n) else |_| {}
    }

    const local = init.environ_map.get("LOCALAPPDATA") orelse return log("LOCALAPPDATA is not set", .{});
    const discord = try std.fs.path.join(gpa, &.{ local, "Discord" });
    const folder = newestPhoenix(io, gpa, discord) catch |err| return log("no phoenix-* folder under {s}: {t}", .{ discord, err });
    const exe = try std.fs.path.join(gpa, &.{ folder, "Discord.exe" });

    var head: [4096]u8 = undefined;
    const id = if (Dir.cwd().readFile(io, exe, &head)) |bytes| build_id.fromHeaders(bytes) else |_| null;
    const matched = if (id) |i| findBuild(io, gpa, here, i) else null;

    if (matched) |b| {
        log("woycord {s}, {s}: build {s} matched", .{ version, exe, b.versionStr() });
    } else if (id) |i| {
        log("{s}: no build file matches (pe_hash 0x{x}, checksum 0x{x}, size 0x{x}), starting Discord without woycord", .{ exe, i.pe_hash, i.pe_checksum, i.size_of_image });
    } else {
        log("{s}: could not read its headers, starting Discord without woycord", .{exe});
    }
    const dll = if (matched != null) try std.fs.path.join(gpa, &.{ here, "woycord.dll" }) else null;
    try platform.launch(io, gpa, exe, folder, dll);
    // After Discord is on its way, so nobody has to answer to get it.
    if (id != null and matched == null)
        sayUnsupported(io, gpa, here, std.fs.path.basename(folder)["phoenix-".len..]) catch |err| log("could not show the message: {t}", .{err});
}

/// Holds the Discord version someone chose "Don't show again" for. The next
/// unsupported one is news again.
const dont_warn = "dont-warn.txt";

fn sayUnsupported(io: Io, gpa: std.mem.Allocator, here: []const u8, discord: []const u8) !void {
    const path = try std.fs.path.join(gpa, &.{ here, dont_warn });
    var buf: [64]u8 = undefined;
    if (Dir.cwd().readFile(io, path, &buf)) |known| {
        if (std.mem.eql(u8, std.mem.trim(u8, known, " \r\n"), discord)) return;
    } else |_| {}
    const answer = try os.ask(gpa, .{
        .title = "Woycord",
        .heading = try std.fmt.allocPrint(gpa, "Woycord doesn't support Discord {s} yet", .{discord}),
        .text = "Discord will run without it until you install a version of Woycord that does.",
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

/// The phoenix-<version> folder with the highest version.
fn newestPhoenix(io: Io, gpa: std.mem.Allocator, discord: []const u8) ![]const u8 {
    var dir = try Dir.cwd().openDir(io, discord, .{ .iterate = true });
    defer dir.close(io);
    var best: ?[]const u8 = null;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, "phoenix-")) continue;
        if (best == null or newer(entry.name["phoenix-".len..], best.?["phoenix-".len..]))
            best = try gpa.dupe(u8, entry.name);
    }
    return std.fs.path.join(gpa, &.{ discord, best orelse return error.FileNotFound });
}

fn newer(a: []const u8, b: []const u8) bool {
    var ia = std.mem.splitScalar(u8, a, '.');
    var ib = std.mem.splitScalar(u8, b, '.');
    while (true) {
        const pa = ia.next();
        const pb = ib.next();
        if (pa == null or pb == null) return pb == null and pa != null;
        const na = std.fmt.parseInt(u64, pa.?, 10) catch 0;
        const nb = std.fmt.parseInt(u64, pb.?, 10) catch 0;
        if (na != nb) return na > nb;
    }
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

test "newer" {
    try std.testing.expect(newer("2.0.101400", "2.0.101321"));
    try std.testing.expect(!newer("2.0.9", "2.0.10"));
    try std.testing.expect(newer("2.0.1.1", "2.0.1"));
}

test {
    _ = build_id;
    _ = platform;
}
