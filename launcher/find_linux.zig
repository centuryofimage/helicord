//! Where Discord is on Linux, for the launcher and the installer.
//!
//! Packages put it in different places. The folders and names to look through
//! are from Equilotl, Equicord's installer, which has met most of them:
//! https://github.com/Equicord/Equilotl, find_discord_linux.go and
//! constants.go at 7e144b020cb1961abb98076aaee9025659045004.
//! Copyright (c) 2023 Vendicated and Vencord contributors, GPL-3.0.
//!
//! Left out: Flatpak, whose Discord only runs inside its sandbox, where our
//! files aren't, and Snap, which Equilotl doesn't support either.

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;
const Map = std.process.Environ.Map;

const exe_name = "discord-phoenix";

/// In our folder: where the user said Discord is. The installer writes it.
pub const saved_name = "discord.txt";

pub const Found = struct {
    /// Links followed, since Discord looks for its libraries beside the real file.
    exe: []const u8,
    /// Everything of Discord's is in here.
    folder: []const u8,
    /// From a folder's name; null when none says.
    version: ?[]const u8,
};

const names = [_][]const u8{
    "discord",             "Discord",            "discord-phoenix",
    "discord-ptb",         "discordptb",         "DiscordPTB",
    "discord-canary",      "discordcanary",      "DiscordCanary",
    "discord-development", "discorddevelopment", "DiscordDevelopment",
};
const folders = [_][]const u8{ "/usr/share", "/usr/lib", "/usr/lib64", "/opt" };
const home_folders = [_][]const u8{ "Applications", "AppImages", ".local/share", ".local/bin", ".dvm", ".config" };

/// HELICORD_DISCORD if it's set, and nothing else then. Otherwise what the
/// user chose while installing, the PATH, and the usual places. `ours` is
/// the folder saved_name is in.
pub fn find(io: Io, gpa: Allocator, env: *const Map, ours: []const u8) !Found {
    if (env.get("HELICORD_DISCORD")) |given| return at(io, gpa, given);
    if (Dir.cwd().readFileAlloc(io, try join(gpa, &.{ ours, saved_name }), gpa, .limited(4096))) |saved| {
        if (at(io, gpa, std.mem.trim(u8, saved, "\r\n"))) |f| return f else |_| {}
    } else |_| {}

    var path = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", ':');
    while (path.next()) |dir| for ([_][]const u8{ exe_name, "discord", "Discord" }) |name|
        return at(io, gpa, try join(gpa, &.{ dir, name })) catch continue;

    if (env.get("XDG_CONFIG_HOME")) |config| if (in(io, gpa, config)) |f| return f else |_| {};
    for (folders) |dir| return in(io, gpa, dir) catch continue;
    if (env.get("HOME")) |home| for (home_folders) |dir|
        return in(io, gpa, try join(gpa, &.{ home, dir })) catch continue;
    return error.FileNotFound;
}

fn in(io: Io, gpa: Allocator, dir: []const u8) !Found {
    for (names) |name| return at(io, gpa, try join(gpa, &.{ dir, name })) catch continue;
    return error.FileNotFound;
}

/// `path` is the exe, Discord's start script, the folder with bin/ in it, or
/// one with phoenix-<version> folders.
fn at(io: Io, gpa: Allocator, path: []const u8) !Found {
    const real = try Dir.cwd().realPathFileAlloc(io, path, gpa);
    if (std.mem.eql(u8, std.fs.path.basename(real), exe_name) and isFile(io, real)) return found(io, gpa, real);
    const folder = if (isFile(io, real)) std.fs.path.dirname(real) orelse "/" else real;
    for ([_][]const u8{ "bin/" ++ exe_name, exe_name }) |rel| {
        const exe = Dir.cwd().realPathFileAlloc(io, try join(gpa, &.{ folder, rel }), gpa) catch continue;
        if (isFile(io, exe)) return found(io, gpa, exe);
    }

    var dir = try Dir.cwd().openDir(io, folder, .{ .iterate = true });
    defer dir.close(io);
    var best: ?[]const u8 = null;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        const v = versionIn(entry.name) orelse continue;
        dir.access(io, try join(gpa, &.{ entry.name, "bin", exe_name }), .{}) catch continue;
        if (best == null or newer(v, versionIn(best.?).?)) best = try gpa.dupe(u8, entry.name);
    }
    const name = best orelse return error.FileNotFound;
    return found(io, gpa, try Dir.cwd().realPathFileAlloc(io, try join(gpa, &.{ folder, name, "bin", exe_name }), gpa));
}

fn found(io: Io, gpa: Allocator, exe: []const u8) !Found {
    const beside = std.fs.path.dirname(exe).?;
    // What's above bin/ is only Discord's when its package file is there; it
    // could also be /usr.
    const above = std.fs.path.dirname(beside) orelse "/";
    const whole = isFile(io, try join(gpa, &.{ above, "discord-packaging.json" }));
    const folder = if (whole) above else beside;
    return .{ .exe = exe, .folder = folder, .version = versionIn(std.fs.path.basename(folder)) };
}

/// "2.0.101652" in "phoenix-2.0.101652" or by itself.
fn versionIn(name: []const u8) ?[]const u8 {
    const v = if (std.mem.startsWith(u8, name, "phoenix-")) name["phoenix-".len..] else name;
    var parts = std.mem.splitScalar(u8, v, '.');
    var n: usize = 0;
    while (parts.next()) |p| : (n += 1) _ = std.fmt.parseInt(u32, p, 10) catch return null;
    return if (n == 3) v else null;
}

fn newer(a: []const u8, b: []const u8) bool {
    const x = std.SemanticVersion.parse(a) catch return false;
    const y = std.SemanticVersion.parse(b) catch return true;
    return x.order(y) == .gt;
}

fn isFile(io: Io, path: []const u8) bool {
    const st = Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .file;
}

fn join(gpa: Allocator, parts: []const []const u8) ![]u8 {
    return std.fs.path.join(gpa, parts);
}

test "versionIn" {
    try std.testing.expectEqualStrings("2.0.101652", versionIn("phoenix-2.0.101652").?);
    try std.testing.expectEqualStrings("2.0.101652", versionIn("2.0.101652").?);
    for ([_][]const u8{ "discord", "app-1.0.9274", "phoenix-", "2.0", "bin" }) |s|
        try std.testing.expect(versionIn(s) == null);
}

test "finds Discord from its folder, its script, a link and versioned folders" {
    // Paths are compared as text, and Windows writes them with backslashes.
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    for ([_][]const u8{ "opt/discord", "cfg/discord/phoenix-2.0.99", "cfg/discord/phoenix-2.0.100" }) |d| {
        try tmp.dir.createDirPath(io, try join(gpa, &.{ d, "bin" }));
        for ([_][]const u8{ "bin/" ++ exe_name, "Discord", "discord-packaging.json" }) |f|
            try tmp.dir.writeFile(io, .{ .sub_path = try join(gpa, &.{ d, f }), .data = "" });
    }
    const opt = try join(gpa, &.{ root, "opt/discord" });
    for ([_][]const u8{ "opt/discord", "opt/discord/Discord", "opt/discord/bin/" ++ exe_name }) |p|
        try std.testing.expectEqualStrings(opt, (try at(io, gpa, try join(gpa, &.{ root, p }))).folder);
    const f = try in(io, gpa, try join(gpa, &.{ root, "cfg" }));
    try std.testing.expectEqualStrings("2.0.100", f.version.?);

    var env: Map = .init(gpa);
    try tmp.dir.createDirPath(io, "path");
    try tmp.dir.symLink(io, "../opt/discord/Discord", "path/discord", .{});
    try env.put("PATH", try join(gpa, &.{ root, "path" }));
    try std.testing.expectEqualStrings(opt, (try find(io, gpa, &env, root)).folder);
    try tmp.dir.writeFile(io, .{ .sub_path = saved_name, .data = try join(gpa, &.{ root, "cfg/discord" }) });
    try std.testing.expectEqualStrings("2.0.100", (try find(io, gpa, &env, root)).version.?);
    try env.put("HELICORD_DISCORD", "/nowhere");
    try std.testing.expectError(error.FileNotFound, find(io, gpa, &env, root));
}
