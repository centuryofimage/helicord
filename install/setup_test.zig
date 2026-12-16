//! Install, update, rollback and uninstall against a temporary folder.

const std = @import("std");
const setup = @import("setup.zig");
const os = setup.os;
const linux = @import("builtin").os.tag == .linux;
const Dir = std.Io.Dir;
const io = std.testing.io;
const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;

const Entry = struct { []const u8, []const u8 };

const v1 = [_]Entry{
    .{ os.launcher_name, "launcher 1" },
    .{ os.core_name, "core 1" },
    .{ "builds/1.toml", "build 1" },
    .{ "builds/gone.toml", "only in 1" },
};
const v2 = [_]Entry{
    .{ os.launcher_name, "launcher 2" },
    .{ os.core_name, "core 2" },
    .{ "builds/1.toml", "build 1" },
    .{ "builds/2.toml", "only in 2" },
};

const World = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    root: []const u8,

    fn init(w: *World) !void {
        w.arena = .init(std.testing.allocator);
        w.tmp = std.testing.tmpDir(.{ .iterate = true });
        w.root = try w.tmp.dir.realPathFileAlloc(io, ".", w.arena.allocator());
        try w.release("r1", "1.0.0", &v1);
        try w.release("r2", "2.0.0", &v2);
    }

    fn deinit(w: *World) void {
        w.tmp.cleanup();
        w.arena.deinit();
    }

    fn path(w: *World, rel: []const u8) ![]const u8 {
        return std.fs.path.join(w.arena.allocator(), &.{ w.root, rel });
    }

    fn release(w: *World, name: []const u8, version: []const u8, entries: []const Entry) !void {
        const gpa = w.arena.allocator();
        var dir = try w.tmp.dir.createDirPathOpen(io, name, .{});
        defer dir.close(io);
        try dir.createDirPath(io, "builds");
        const files = try gpa.alloc(setup.File, entries.len);
        for (entries, files) |e, *f| {
            try dir.writeFile(io, .{ .sub_path = e[0], .data = e[1] });
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(e[1], &digest, .{});
            f.* = .{ .path = e[0], .size = e[1].len, .sha256 = try gpa.dupe(u8, &std.fmt.bytesToHex(digest, .lower)) };
        }
        const m: setup.Manifest = .{ .version = version, .files = files };
        try dir.writeFile(io, .{ .sub_path = setup.manifest_name, .data = try std.json.Stringify.valueAlloc(gpa, m, .{}) });
    }

    fn at(w: *World, payload: []const u8) !setup.Setup {
        return .{ .gpa = w.arena.allocator(), .io = io, .paths = .{
            .home = try w.path("home"),
            .discord = try w.path("Discord"),
            .payload = try w.path(payload),
            .start_menu = try w.path("menu"),
            .update_source = null,
        } };
    }

    /// The home folder holds `entries`, the record and the `extra` files, and
    /// nothing else.
    fn expectHome(w: *World, entries: []const Entry, extra: usize) !void {
        const gpa = w.arena.allocator();
        var home = try w.tmp.dir.openDir(io, "home", .{ .iterate = true });
        defer home.close(io);
        for (entries) |e| try expectEqualStrings(e[1], try home.readFileAlloc(io, e[0], gpa, .unlimited));
        var walker = try home.walk(gpa);
        var files: usize = 0;
        while (try walker.next(io)) |entry| {
            if (entry.kind == .file) files += 1;
        }
        try std.testing.expectEqual(entries.len + 1 + extra, files);
    }

    fn has(w: *World, rel: []const u8) bool {
        return if (w.tmp.dir.access(io, rel, .{})) |_| true else |_| false;
    }
};

test "install, update, uninstall" {
    var w: World = undefined;
    try w.init();
    defer w.deinit();

    var s = try w.at("r1");
    try s.install();
    try w.expectHome(&v1, 0);
    try expect(w.has("menu/" ++ os.shortcut_name));
    try expectEqualStrings("1.0.0", (try s.status()).installed.?);

    try w.tmp.dir.createDirPath(io, "home/plugins");
    try w.tmp.dir.writeFile(io, .{ .sub_path = "home/plugins/mine.dll", .data = "x" });
    try w.tmp.dir.writeFile(io, .{ .sub_path = "home/helicord.log", .data = "x" });
    try w.tmp.dir.writeFile(io, .{ .sub_path = "home/settings.json", .data = "{}" });
    try w.tmp.dir.writeFile(io, .{ .sub_path = "home/dont-warn.txt", .data = "2.0.1" });
    var s2 = try w.at("r2");
    try s2.install();
    try w.expectHome(&v2, 4);
    const st = try s2.status();
    try expectEqualStrings("2.0.0", st.installed.?);
    try std.testing.expectEqual(0, st.damaged);

    try s2.uninstall(false);
    try expect(!w.has("home/" ++ os.core_name) and !w.has("home/builds") and !w.has("home/installed.json") and !w.has("menu/" ++ os.shortcut_name));
    try expect(w.has("home/plugins/mine.dll") and w.has("home/helicord.log") and w.has("home/settings.json"));
    try std.testing.expectError(error.Failed, s2.uninstall(false));

    try s2.install();
    try s2.uninstall(true);
    try expect(!w.has("home"));
}

test "takes the place of Discord's starter, and gives it back" {
    if (linux) return error.SkipZigTest;
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    const gpa = w.arena.allocator();
    // It has to be a real exe to get resources; ours is at hand.
    const self = try std.process.executablePathAlloc(io, gpa);
    const launcher = try Dir.cwd().readFileAlloc(io, self, gpa, .unlimited);
    const discords = try std.mem.concat(gpa, u8, &.{ launcher, "discord-launcher-capability-version=7;" });
    try w.release("real", "1.0.0", &.{ .{ os.launcher_name, launcher }, .{ os.core_name, "core" } });
    try w.tmp.dir.createDirPath(io, "Discord");
    const root: std.Io.Dir.WriteFileOptions = .{ .sub_path = "Discord/Discord.exe", .data = discords };
    try w.tmp.dir.writeFile(io, root);

    const is = struct {
        fn original(world: *World, name: []const u8, want: []const u8) !void {
            const got = try world.tmp.dir.readFileAlloc(io, name, world.arena.allocator(), .unlimited);
            try expect(std.mem.eql(u8, got, want));
        }
    };
    var s = try w.at("real");
    // The second time it replaces our own.
    for (0..2) |_| {
        try s.install();
        try is.original(&w, "Discord/Discord.original.exe", discords);
        const ours = try w.tmp.dir.readFileAlloc(io, "Discord/Discord.exe", gpa, .unlimited);
        try expect(std.mem.indexOf(u8, ours, "discord-launcher-capability-version=7;") != null);
        try expect(std.mem.indexOf(u8, ours, s.paths.home) != null);
        try expect(!w.has("menu/" ++ os.shortcut_name) and !w.has("Discord/Discord.original.exe.new"));
        try expect(!(try s.status()).displaced);
    }
    try s.uninstall(false);
    try is.original(&w, "Discord/Discord.exe", discords);
    try expect(!w.has("Discord/Discord.original.exe"));

    // A Discord update puts its own back: said, not fought, and gone after an uninstall.
    try s.install();
    const newer = try std.mem.concat(gpa, u8, &.{ discords, "newer" });
    try w.tmp.dir.writeFile(io, .{ .sub_path = "Discord/Discord.exe", .data = newer });
    try expect((try s.status()).displaced);
    try s.install();
    try is.original(&w, "Discord/Discord.original.exe", newer);
    try w.tmp.dir.writeFile(io, root);
    try s.uninstall(false);
    try is.original(&w, "Discord/Discord.exe", discords);
    try expect(!w.has("Discord/Discord.original.exe"));
}

test "a failure at any step puts the old version back" {
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    var s = try w.at("r1");
    try s.install();
    // dll, launcher, new build, removed build, record.
    for (0..5) |step| {
        var bad = try w.at("r2");
        bad.fault = .{ .at_step = step };
        try std.testing.expectError(error.Failed, bad.install());
        try w.expectHome(&v1, 0);

        bad = try w.at("r2");
        bad.fault = .{ .at_step = step };
        try std.testing.expectError(error.Failed, bad.uninstall(false));
        try w.expectHome(&v1, 0);
    }
}

test "a killed installer is undone by the next run" {
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    for (0..5) |step| {
        var s = try w.at("r1");
        try s.install();
        var bad = try w.at("r2");
        bad.fault = .{ .at_step = step, .crash = true };
        try std.testing.expectError(error.Failed, bad.install());
        try expect(w.has("home/.update-0/journal.json"));
        // Recovers to 1, then has nothing to do but the record.
        try s.install();
        try w.expectHome(&v1, 0);
    }
}

test "a file in use stops the update before it starts" {
    // On Linux nothing has to be.
    if (linux) return error.SkipZigTest;
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    var s = try w.at("r1");
    try s.install();

    const dll = try w.path("home/" ++ os.core_name);
    const held = try os.holdForTest(w.arena.allocator(), dll);
    var s2 = try w.at("r2");
    try std.testing.expectError(error.Failed, s2.install());
    try expect(std.mem.indexOf(u8, s2.message, "Quit Discord") != null);
    try std.testing.expectError(error.Failed, s2.uninstall(false));
    try w.expectHome(&v1, 0);
    // Same files: nothing to replace, so it doesn't matter.
    try s.install();
    os.releaseForTest(held);
    try s2.install();
    try w.expectHome(&v2, 0);
}

test "refuses a damaged release, and Discord's folder" {
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    try w.tmp.dir.writeFile(io, .{ .sub_path = "r2/" ++ os.core_name, .data = "core X" });
    var s = try w.at("r2");
    try std.testing.expectError(error.Failed, s.install());
    try expect(!w.has("home"));

    s = try w.at("r1");
    s.paths.home = try w.path("Discord/helicord");
    try std.testing.expectError(error.Failed, s.install());
    s.paths.home = try w.path("x/../Discord/helicord");
    try std.testing.expectError(error.Failed, s.install());
    try expect(!w.has("Discord"));
}

test "installs over a copy without a record" {
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    try w.tmp.dir.createDirPath(io, "home/builds");
    for ([_][]const u8{ "home/" ++ os.core_name, "home/" ++ os.launcher_name, "home/builds/1.toml" }) |p|
        try w.tmp.dir.writeFile(io, .{ .sub_path = p, .data = "old" });
    var s = try w.at("r1");
    try expectEqualStrings("", (try s.status()).installed.?);
    try s.install();
    try w.expectHome(&v1, 0);
}
