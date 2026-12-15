//! woycord-install: puts woycord in place, or takes it out.
//!
//!     woycord-install status      what's installed, and which Discord builds we support
//!     woycord-install install     copy woycord to %APPDATA%\woycord
//!     woycord-install uninstall   remove it again (logs stay)
//!
//! Installing copies woycord-launcher.exe, woycord.dll and the build files to
//! %APPDATA%\woycord. Nothing goes under %LOCALAPPDATA%\Discord: the launcher
//! starts Discord with the core loaded (launcher/main.zig).
//!
//! Earlier versions put a version.dll shim next to Discord.exe. Phoenix never
//! loads it (DependentLoadFlags 0x800), so install and uninstall remove ours
//! wherever they find it, and leave any version.dll that isn't ours alone.
//!
//! Files come from next to this exe, and the build files from builds\ beside
//! it or one level up (zig-out\builds).

const std = @import("std");
const build_id = @import("build_id");
const Io = std.Io;
const Dir = std.Io.Dir;

const usage =
    \\usage: woycord-install status | install | uninstall
    \\
;

/// Marks a leftover version.dll shim as ours: its forwarding table's export name.
const shim_marker = "woy_shim_real";

const Phoenix = struct {
    name: []const u8, // phoenix-2.0.101321
    version: []const u8, // 2.0.101321
    identity: ?build_id.Identity,
    shim: enum { none, ours, foreign }, // a leftover version.dll
};

const Ctx = struct {
    gpa: std.mem.Allocator,
    io: Io,
    out: *Io.Writer,
    discord: []const u8, // %LOCALAPPDATA%\Discord
    home: []const u8, // %APPDATA%\woycord
    payload: []const u8, // directory of this exe
    builds: []build_id.Build,
    builds_dir: ?[]const u8,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);

    var buf: [16 * 1024]u8 = undefined;
    var file_writer: Io.File.Writer = .init(.stdout(), io, &buf);
    const out = &file_writer.interface;
    defer out.flush() catch {};

    if (args.len != 2) {
        try out.writeAll(usage);
        try out.flush();
        std.process.exit(2);
    }

    const local = init.environ_map.get("LOCALAPPDATA") orelse return fail(out, "LOCALAPPDATA is not set", .{});
    const roaming = init.environ_map.get("APPDATA") orelse return fail(out, "APPDATA is not set", .{});
    const payload = try std.process.executableDirPathAlloc(io, gpa);

    var ctx: Ctx = .{
        .gpa = gpa,
        .io = io,
        .out = out,
        .discord = try std.fs.path.join(gpa, &.{ local, "Discord" }),
        .home = try std.fs.path.join(gpa, &.{ roaming, "woycord" }),
        .payload = payload,
        .builds = &.{},
        .builds_dir = null,
    };
    try loadBuilds(&ctx);

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "status")) {
        try status(&ctx);
    } else if (std.mem.eql(u8, cmd, "install")) {
        try install(&ctx);
    } else if (std.mem.eql(u8, cmd, "uninstall")) {
        try uninstall(&ctx);
    } else {
        try out.writeAll(usage);
        try out.flush();
        std.process.exit(2);
    }
}

fn fail(out: *Io.Writer, comptime fmt: []const u8, args: anytype) !void {
    try out.print(fmt ++ "\n", args);
    try out.flush();
    std.process.exit(1);
}

/// Build files shipped with this installer.
fn loadBuilds(ctx: *Ctx) !void {
    const candidates = [_][]const u8{
        try std.fs.path.join(ctx.gpa, &.{ ctx.payload, "builds" }),
        try std.fs.path.join(ctx.gpa, &.{ ctx.payload, "..", "builds" }),
    };
    for (candidates) |path| {
        var dir = Dir.cwd().openDir(ctx.io, path, .{ .iterate = true }) catch continue;
        defer dir.close(ctx.io);
        var list: std.ArrayList(build_id.Build) = .empty;
        var it = dir.iterate();
        while (try it.next(ctx.io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
            var head: [4096]u8 = undefined;
            // A prefix is enough: [build] comes first.
            const text = dir.readFile(ctx.io, entry.name, &head) catch continue;
            if (build_id.parseBuild(text)) |b| try list.append(ctx.gpa, b);
        }
        ctx.builds = list.items;
        ctx.builds_dir = path;
        return;
    }
}

fn buildFor(ctx: *const Ctx, id: build_id.Identity) ?*const build_id.Build {
    for (ctx.builds) |*b| if (b.id.eql(id)) return b;
    return null;
}

/// Every phoenix-<version> folder, newest first.
fn listPhoenix(ctx: *const Ctx) ![]Phoenix {
    var list: std.ArrayList(Phoenix) = .empty;
    var dir = Dir.cwd().openDir(ctx.io, ctx.discord, .{ .iterate = true }) catch return list.items;
    defer dir.close(ctx.io);
    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, "phoenix-")) continue;
        const name = try ctx.gpa.dupe(u8, entry.name);
        const exe = try std.fs.path.join(ctx.gpa, &.{ name, "Discord.exe" });
        var head: [4096]u8 = undefined;
        const identity = if (dir.readFile(ctx.io, exe, &head)) |bytes| build_id.fromHeaders(bytes) else |_| null;
        try list.append(ctx.gpa, .{
            .name = name,
            .version = name["phoenix-".len..],
            .identity = identity,
            .shim = try shimState(ctx, dir, name),
        });
    }
    std.mem.sort(Phoenix, list.items, {}, newerFirst);
    return list.items;
}

fn newerFirst(_: void, a: Phoenix, b: Phoenix) bool {
    var ia = std.mem.splitScalar(u8, a.version, '.');
    var ib = std.mem.splitScalar(u8, b.version, '.');
    while (true) {
        const pa = ia.next();
        const pb = ib.next();
        if (pa == null or pb == null) return pb == null and pa != null;
        const na = std.fmt.parseInt(u64, pa.?, 10) catch 0;
        const nb = std.fmt.parseInt(u64, pb.?, 10) catch 0;
        if (na != nb) return na > nb;
    }
}

fn shimState(ctx: *const Ctx, discord: Dir, folder: []const u8) !@FieldType(Phoenix, "shim") {
    const path = try std.fs.path.join(ctx.gpa, &.{ folder, "version.dll" });
    const bytes = discord.readFileAlloc(ctx.io, path, ctx.gpa, .limited(16 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return .none,
        else => return .foreign,
    };
    return if (std.mem.indexOf(u8, bytes, shim_marker) != null) .ours else .foreign;
}

fn status(ctx: *Ctx) !void {
    const out = ctx.out;
    try out.print("build files: {d}", .{ctx.builds.len});
    if (ctx.builds_dir) |d| try out.print(" (from {s})", .{d});
    try out.writeAll("\n");
    for (ctx.builds) |*b| try out.print("  {s}\n", .{b.versionStr()});

    const folders = try listPhoenix(ctx);
    if (folders.len == 0) try out.print("no phoenix-* folders under {s}\n", .{ctx.discord});
    for (folders, 0..) |p, i| {
        const supported = if (p.identity) |id| buildFor(ctx, id) != null else false;
        try out.print("{s}{s}: {s}", .{
            p.name,
            if (i == 0) " (newest)" else "",
            if (supported) "supported" else "no build file",
        });
        switch (p.shim) {
            .none => {},
            .ours => try out.writeAll(", old woycord version.dll still there (install or uninstall removes it)"),
            .foreign => try out.writeAll(", has a version.dll that isn't ours"),
        }
        try out.writeByte('\n');
    }

    var home = Dir.cwd().openDir(ctx.io, ctx.home, .{}) catch {
        try out.print("not installed ({s} doesn't exist)\n", .{ctx.home});
        return;
    };
    defer home.close(ctx.io);
    for (payload_files) |name| {
        const there = if (home.access(ctx.io, name, .{})) |_| true else |_| false;
        try out.print("{s}\\{s}: {s}\n", .{ ctx.home, name, if (there) "present" else "missing" });
    }
}

/// What install copies to %APPDATA%\woycord, besides builds\.
const payload_files = [_][]const u8{ "woycord-launcher.exe", "woycord.dll" };

fn install(ctx: *Ctx) !void {
    const out = ctx.out;
    if (ctx.builds_dir == null) return fail(out, "no build files found next to {s}", .{ctx.payload});

    const cwd = Dir.cwd();
    try cwd.createDirPath(ctx.io, ctx.home);
    var home = try cwd.openDir(ctx.io, ctx.home, .{});
    defer home.close(ctx.io);
    var payload = try cwd.openDir(ctx.io, ctx.payload, .{});
    defer payload.close(ctx.io);
    for (payload_files) |name| {
        Dir.copyFile(payload, name, home, name, ctx.io, .{}) catch |err| switch (err) {
            error.AccessDenied, error.FileBusy => return fail(out, "{s}\\{s} is in use; quit Discord and run install again", .{ ctx.home, name }),
            else => return err,
        };
    }

    try home.createDirPath(ctx.io, "builds");
    var builds_out = try home.openDir(ctx.io, "builds", .{});
    defer builds_out.close(ctx.io);
    var builds_in = try cwd.openDir(ctx.io, ctx.builds_dir.?, .{ .iterate = true });
    defer builds_in.close(ctx.io);
    var it = builds_in.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
        try Dir.copyFile(builds_in, entry.name, builds_out, entry.name, ctx.io, .{});
    }

    _ = try removeShims(ctx);

    try out.print(
        \\installed to {s}
        \\Start Discord through {s}\woycord-launcher.exe (point your shortcut at it).
        \\It starts Discord with woycord when a build file matches, and without it otherwise.
        \\What happened goes to {s}\launcher.log.
        \\
    , .{ ctx.home, ctx.home, ctx.home });

    const folders = try listPhoenix(ctx);
    if (folders.len == 0) {
        try out.print("note: no phoenix-* folders under {s}; is Discord Phoenix installed?\n", .{ctx.discord});
    } else if (folders[0].identity == null or buildFor(ctx, folders[0].identity.?) == null) {
        try out.print("note: {s} has no build file yet, so Discord will start without woycord\n", .{folders[0].name});
    }
}

/// Deletes our leftover version.dll shims. Returns how many it removed.
fn removeShims(ctx: *Ctx) !usize {
    const out = ctx.out;
    var discord = Dir.cwd().openDir(ctx.io, ctx.discord, .{}) catch return 0;
    defer discord.close(ctx.io);
    var removed: usize = 0;
    for (try listPhoenix(ctx)) |p| {
        if (p.shim != .ours) continue;
        const path = try std.fs.path.join(ctx.gpa, &.{ p.name, "version.dll" });
        discord.deleteFile(ctx.io, path) catch |err| {
            try out.print("could not remove old shim {s}\\version.dll: {t}\n", .{ p.name, err });
            continue;
        };
        try out.print("removed old shim {s}\\version.dll\n", .{p.name});
        removed += 1;
    }
    return removed;
}

fn uninstall(ctx: *Ctx) !void {
    const out = ctx.out;
    _ = try removeShims(ctx);
    var home = Dir.cwd().openDir(ctx.io, ctx.home, .{}) catch {
        try out.writeAll("not installed\n");
        return;
    };
    defer home.close(ctx.io);
    var busy = false;
    for (payload_files) |name| {
        home.deleteFile(ctx.io, name) catch |err| switch (err) {
            error.FileNotFound => {},
            error.AccessDenied, error.FileBusy => {
                try out.print("{s}\\{s} is in use\n", .{ ctx.home, name });
                busy = true;
            },
            else => return err,
        };
    }
    home.deleteTree(ctx.io, "builds") catch |err| try out.print("could not remove builds: {t}\n", .{err});
    if (busy) return fail(out, "quit Discord and run uninstall again", .{});
    try out.print("removed woycord from {s}; logs were left there. Point your Discord shortcut back at Discord.\n", .{ctx.home});
}
