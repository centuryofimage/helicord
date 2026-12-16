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

test "takes the place of the client, and gives it back" {
    if (linux) return error.SkipZigTest;
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    const gpa = w.arena.allocator();
    // It has to be a real exe to get a resource; ours is at hand.
    const launcher = try Dir.cwd().readFileAlloc(io, try std.process.executablePathAlloc(io, gpa), gpa, .unlimited);
    const client = try std.mem.concat(gpa, u8, &.{ launcher, "the client" });
    const id = @import("build_id").fromHeaders(client[0..4096]).?;
    const build = try std.fmt.allocPrint(gpa, "[build]\nversion = \"2.0.1\"\npe_hash = 0x{x}\npe_checksum = 0x{x}\nsize_of_image = 0x{x}\n", .{ id.pe.pe_hash, id.pe.pe_checksum, id.pe.size_of_image });
    try w.release("real", "1.0.0", &.{ .{ os.launcher_name, launcher }, .{ os.core_name, "core" }, .{ "builds/2.0.1.toml", build } });

    const is = struct {
        fn same(world: *World, name: []const u8, want: []const u8) !void {
            const got = try world.tmp.dir.readFileAlloc(io, name, world.arena.allocator(), .unlimited);
            try expect(std.mem.eql(u8, got, want));
        }
        fn put(world: *World, name: []const u8, data: []const u8) !void {
            try world.tmp.dir.createDirPath(io, std.fs.path.dirnamePosix(name).?);
            try world.tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
        }
    };
    const exe = "Discord/phoenix-2.0.1/Discord.exe";
    const original = "Discord/phoenix-2.0.1/Discord.original.exe";
    try is.put(&w, exe, client);
    // As 0.0.1 left it once Discord had put its starter back.
    try is.put(&w, "Discord/Discord.exe", "starter");
    try is.put(&w, "Discord/Discord.original.exe", "starter");

    var s = try w.at("real");
    // The second time it replaces our own.
    for (0..2) |_| {
        try s.install();
        try is.same(&w, original, client);
        const ours = try w.tmp.dir.readFileAlloc(io, exe, gpa, .unlimited);
        try expect(std.mem.indexOf(u8, ours, s.paths.home) != null);
        try expect(!w.has("menu/" ++ os.shortcut_name) and !w.has(original ++ ".new"));
        try is.same(&w, "Discord/Discord.exe", "starter");
        try expect(!w.has("Discord/Discord.original.exe"));
        const st = try s.status();
        try expect(!st.displaced and st.phoenix[0].supported);
    }

    // A new version comes without us, and isn't touched while we don't know it.
    try is.put(&w, "Discord/phoenix-2.0.2/Discord.exe", "new client");
    try expect((try s.status()).displaced);
    try s.install();
    try is.same(&w, "Discord/phoenix-2.0.2/Discord.exe", "new client");
    try expect(w.has("menu/" ++ os.shortcut_name));

    try s.uninstall(false);
    try is.same(&w, exe, client);
    try is.same(&w, "Discord/phoenix-2.0.2/Discord.exe", "new client");
    try expect(!w.has(original));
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
