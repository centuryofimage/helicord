//! Installing, updating and removing helicord. The command line (main.zig) and
//! the window (capi.zig, gui/) both call this, so there's one implementation.
//!
//! Everything lives in one folder, by default %APPDATA%\helicord or
//! ~/.local/share/helicord. installed.json there records the version and the hash of every file we put in it; any
//! other file (settings.json, logs, plugins\) is the user's and is never touched, except by a
//! purge. In Discord's folder one file changes: the client's Discord.exe
//! (windows.zig, Client).
//!
//! A change is staged in .update-<n>\ first and then moved into place one
//! rename at a time, with a journal. If a step fails, or the process dies,
//! the journal says how to put the old files back (docs/release.md).

const std = @import("std");
const builtin = @import("builtin");
const build_id = @import("build_id");
const finder = @import("find_discord");
pub const os = switch (builtin.os.tag) {
    .windows => @import("windows.zig"),
    .linux => @import("linux.zig"),
    else => @compileError("helicord-install: not ported to this system"),
};
const linux = builtin.os.tag == .linux;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;

pub const version: []const u8 = @import("version").string;

/// Where updates are published: the URL (or path) of a release's .json file.
/// HELICORD_UPDATE_URL or --from override it.
const default_update_source: ?[]const u8 = "https://github.com/centuryofimage/helicord/releases/latest/download/helicord-" ++
    (if (linux) "linux" else "windows") ++ "-x64.json";

const user_agent = "helicord-update/" ++ version;
pub const record_name = "installed.json";
pub const manifest_name = "manifest.json";
/// The core's, written while Discord runs.
const settings_name = "settings.json";
/// The launcher's "Don't show again" (launcher/main.zig).
const dont_warn_name = "dont-warn.txt";
/// How a check or update that Discord or the launcher started went (main.zig, `--report`).
pub const report_name = "update.json";
const journal_name = "journal.json";
const work_prefix = ".update-";
const max_manifest = 1 << 20;
const max_archive = 128 << 20;

pub const File = struct {
    /// Relative, with forward slashes.
    path: []const u8,
    size: u64,
    sha256: []const u8,
};

pub const Archive = struct { name: []const u8, size: u64, sha256: []const u8 };

/// manifest.json in a release, installed.json in the home folder, and the
/// published file an update starts from (the only one with `archive`).
pub const Manifest = struct {
    format: u32 = 1,
    version: []const u8,
    commit: []const u8 = "",
    discord_builds: []const []const u8 = &.{},
    files: []const File,
    archive: ?Archive = null,
};

pub const Paths = struct {
    home: []const u8,
    /// "" when it isn't known (Linux).
    discord: []const u8,
    /// Linux, where it can be anywhere: what the search found.
    found: ?finder.Found = null,
    /// The user said where Discord is.
    chosen: bool = false,
    /// The release folder to install from.
    payload: []const u8,
    /// Null: leave the menu alone.
    start_menu: ?[]const u8,
    /// Take the place of the client.
    take_client: bool = !linux,
    update_source: ?[]const u8,

    /// The defaults, or the HELICORD_* variables.
    pub fn fromEnv(gpa: Allocator, io: Io, env: *const std.process.Environ.Map) !Paths {
        const places = try os.places(gpa, env);
        const home = if (env.get("HELICORD_HOME")) |h| (if (samePath(h, places.home)) null else h) else null;
        var p: Paths = .{
            .home = home orelse places.home,
            .discord = env.get("HELICORD_DISCORD") orelse "",
            .payload = env.get("HELICORD_PAYLOAD") orelse try std.process.executableDirPathAlloc(io, gpa),
            // A redirected home is a test or a second copy; neither should
            // take over the real shortcut.
            .start_menu = env.get("HELICORD_START_MENU") orelse if (home != null) null else places.start_menu,
            .update_source = env.get("HELICORD_UPDATE_URL") orelse default_update_source,
        };
        p.chosen = p.discord.len > 0;
        // Same for the client, unless it's said which Discord.
        p.take_client = !linux and (home == null or p.chosen);
        if (linux) {
            p.found = finder.find(io, gpa, env, p.home) catch null;
            if (p.found) |f| p.discord = f.folder;
        } else if (!p.chosen) {
            p.discord = try join(gpa, &.{ env.get("LOCALAPPDATA") orelse return error.NoHome, "Discord" });
        }
        return p;
    }
};

pub const Phoenix = struct {
    name: []const u8, // phoenix-2.0.101321
    version: []const u8, // 2.0.101321
    identity: ?build_id.Identity,
    supported: bool = false,
};

pub const Payload = struct {
    manifest: Manifest,
    /// Where each of manifest.files is now.
    sources: []const []const u8,
    builds: []const build_id.Build,
};

pub const Status = struct {
    /// Newest first.
    phoenix: []const Phoenix,
    /// What this installer can install; null when it isn't in a release folder.
    payload: ?Payload,
    /// "" when installed without a record (before there was one).
    installed: ?[]const u8,
    /// Installed files that are missing or differ from the record.
    damaged: usize,
    /// Installed, but not in the newest client: it came with an update.
    displaced: bool = false,
};

pub const Available = struct {
    manifest: Manifest,
    newer: bool,
};

pub const Error = error{Failed} || Allocator.Error;

/// Where a test makes a change stop.
pub const Fault = struct {
    at_step: usize,
    /// Leave everything as it is, like a killed process would.
    crash: bool = false,
};

pub const Setup = struct {
    /// An arena: nothing here is freed one by one.
    gpa: Allocator,
    io: Io,
    paths: Paths,
    /// For a download's proxy.
    env: ?*const std.process.Environ.Map = null,
    /// After a call: what happened, or what went wrong, for the user.
    message: []const u8 = "",
    fault: ?Fault = null,
    /// Replace files Discord has open too: it keeps the old ones until it's restarted.
    while_running: bool = false,

    fn fail(s: *Setup, comptime fmt: []const u8, args: anytype) Error {
        s.message = try std.fmt.allocPrint(s.gpa, fmt, args);
        return error.Failed;
    }

    // --- looking ---

    pub fn status(s: *Setup) Error!Status {
        const payload = try s.loadPayload(s.paths.payload, false);
        const phoenix = try s.listPhoenix();
        const builds = if (payload) |p| p.builds else try s.loadBuilds(try join(s.gpa, &.{ s.paths.home, "builds" }));
        for (phoenix) |*p| if (p.identity) |id| {
            p.supported = for (builds) |*b| {
                if (!b.id.eql(id)) continue;
                if (p.version.len == 0) p.version = try s.gpa.dupe(u8, b.versionStr());
                break true;
            } else false;
        };

        for (phoenix) |*p| if (p.version.len == 0) {
            p.version = "(unknown version)";
        };

        var st: Status = .{ .phoenix = phoenix, .payload = payload, .installed = null, .damaged = 0 };
        var home = Dir.cwd().openDir(s.io, s.paths.home, .{}) catch return st;
        defer home.close(s.io);
        if (try s.readRecord(home)) |r| {
            st.installed = r.version;
            for (r.files) |f| {
                const got = s.hashFile(home, f.path) catch {
                    st.damaged += 1;
                    continue;
                };
                if (!std.mem.eql(u8, &got.sha256, f.sha256)) st.damaged += 1;
            }
        } else if (exists(s.io, home, os.core_name)) st.installed = "";
        if (!linux and s.paths.take_client and st.installed != null and phoenix.len > 0)
            st.displaced = ((try s.clientIn(phoenix[0].name)).state() catch .missing) == .discords;
        return st;
    }

    /// Windows: every phoenix-<version> folder, newest first. Linux: the one found.
    fn listPhoenix(s: *Setup) Error![]Phoenix {
        var list: std.ArrayList(Phoenix) = .empty;
        if (linux) {
            const f = s.paths.found orelse return list.items;
            var head: [4096]u8 = undefined;
            const bytes = Dir.cwd().readFile(s.io, f.exe, &head) catch null;
            try list.append(s.gpa, .{
                .name = f.folder,
                .version = f.version orelse "",
                .identity = if (bytes) |b| build_id.fromHeaders(b) else null,
            });
            return list.items;
        }
        var dir = Dir.cwd().openDir(s.io, s.paths.discord, .{ .iterate = true }) catch return list.items;
        defer dir.close(s.io);
        var it = dir.iterate();
        while (it.next(s.io) catch null) |entry| {
            if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, "phoenix-")) continue;
            const name = try s.gpa.dupe(u8, entry.name);
            var head: [4096]u8 = undefined;
            const bytes = dir.readFile(s.io, try join(s.gpa, &.{ name, if (linux) "" else os.original_name }), &head) catch
                dir.readFile(s.io, try join(s.gpa, &.{ name, "Discord.exe" }), &head) catch null;
            try list.append(s.gpa, .{
                .name = name,
                .version = name["phoenix-".len..],
                .identity = if (bytes) |b| build_id.fromHeaders(b) else null,
            });
        }
        std.mem.sort(Phoenix, list.items, {}, newerFirst);
        return list.items;
    }

    fn loadBuilds(s: *Setup, path: []const u8) Error![]const build_id.Build {
        var list: std.ArrayList(build_id.Build) = .empty;
        var dir = Dir.cwd().openDir(s.io, path, .{ .iterate = true }) catch return list.items;
        defer dir.close(s.io);
        var it = dir.iterate();
        while (it.next(s.io) catch null) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
            var head: [4096]u8 = undefined;
            // A prefix is enough: [build] comes first.
            const text = dir.readFile(s.io, entry.name, &head) catch continue;
            if (build_id.parseBuild(text)) |b| try list.append(s.gpa, b);
        }
        return list.items;
    }

    /// A release folder, or zig-out\bin. With `verify`, every file's hash is
    /// checked. Null when `path` is neither.
    fn loadPayload(s: *Setup, path: []const u8, verify: bool) Error!?Payload {
        var dir = Dir.cwd().openDir(s.io, path, .{}) catch return null;
        defer dir.close(s.io);
        // The installed copy of the installer sits among the installed files,
        // which aren't something to install from.
        if (exists(s.io, dir, record_name)) return null;

        const text = dir.readFileAlloc(s.io, manifest_name, s.gpa, .limited(max_manifest)) catch |err| switch (err) {
            error.FileNotFound => return s.devPayload(path, dir),
            else => return s.fail("Could not read {s}: {t}", .{ manifest_name, err }),
        };
        const m = try s.parseManifest(text, manifest_name);
        const sources = try s.gpa.alloc([]const u8, m.files.len);
        for (m.files, sources) |f, *src| {
            src.* = try join(s.gpa, &.{ path, f.path });
            if (!verify) continue;
            const got = s.hashFile(dir, f.path) catch
                return s.fail("{s} is missing. Extract the whole archive and try again.", .{f.path});
            if (got.size != f.size or !std.mem.eql(u8, &got.sha256, f.sha256))
                return s.fail("{s} is damaged (its hash doesn't match). Download Helicord again.", .{f.path});
        }
        return .{ .manifest = m, .sources = sources, .builds = try s.loadBuilds(try join(s.gpa, &.{ path, "builds" })) };
    }

    /// A build tree has no manifest: take the files zig build puts there.
    fn devPayload(s: *Setup, path: []const u8, dir: Dir) Error!?Payload {
        for ([_][]const u8{ os.launcher_name, os.built_core }) |name| if (!exists(s.io, dir, name)) return null;

        var files: std.ArrayList(File) = .empty;
        var sources: std.ArrayList([]const u8) = .empty;
        try s.addSource(&files, &sources, os.core_name, try join(s.gpa, &.{ path, os.built_core }));
        for ([_][]const u8{os.launcher_name} ++ os.installer_names) |name| {
            if (!exists(s.io, dir, name)) continue;
            try s.addSource(&files, &sources, name, try join(s.gpa, &.{ path, name }));
        }
        for ([_][]const u8{ "builds", "../builds" }) |sub| {
            const builds_path = try join(s.gpa, &.{ path, sub });
            var builds_dir = Dir.cwd().openDir(s.io, builds_path, .{ .iterate = true }) catch continue;
            defer builds_dir.close(s.io);
            var it = builds_dir.iterate();
            while (it.next(s.io) catch null) |entry| {
                if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
                const rel = try std.fmt.allocPrint(s.gpa, "builds/{s}", .{entry.name});
                try s.addSource(&files, &sources, rel, try join(s.gpa, &.{ builds_path, entry.name }));
            }
            return .{
                .manifest = .{ .version = version, .files = files.items },
                .sources = sources.items,
                .builds = try s.loadBuilds(builds_path),
            };
        }
        return null;
    }

    fn addSource(s: *Setup, files: *std.ArrayList(File), sources: *std.ArrayList([]const u8), rel: []const u8, src: []const u8) Error!void {
        const got = s.hashFile(Dir.cwd(), src) catch |err| return s.fail("Could not read {s}: {t}", .{ src, err });
        try files.append(s.gpa, .{ .path = rel, .size = got.size, .sha256 = try s.gpa.dupe(u8, &got.sha256) });
        try sources.append(s.gpa, src);
    }

    fn parseManifest(s: *Setup, text: []const u8, name: []const u8) Error!Manifest {
        const m = std.json.parseFromSliceLeaky(Manifest, s.gpa, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.fail("{s} isn't a Helicord manifest.", .{name}),
        };
        if (m.format != 1) return s.fail("{s} has format {d}, which this installer can't read. Get a newer one.", .{ name, m.format });
        _ = std.SemanticVersion.parse(m.version) catch return s.fail("{s} has a bad version: {s}", .{ name, m.version });
        // These paths get written and deleted, so they're checked whoever
        // the manifest came from.
        for (m.files, 0..) |f, i| {
            if (!validPath(f.path) or f.sha256.len != 64) return s.fail("{s} lists a bad file: {s}", .{ name, f.path });
            for (m.files[0..i]) |other| if (std.ascii.eqlIgnoreCase(other.path, f.path))
                return s.fail("{s} lists {s} twice.", .{ name, f.path });
        }
        return m;
    }

    fn readRecord(s: *Setup, home: Dir) Error!?Manifest {
        const text = home.readFileAlloc(s.io, record_name, s.gpa, .limited(max_manifest)) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return s.fail("Could not read {s}: {t}", .{ record_name, err }),
        };
        return try s.parseManifest(text, record_name);
    }

    const Hashed = struct { size: u64, sha256: [64]u8 };

    fn hashFile(s: *Setup, dir: Dir, path: []const u8) !Hashed {
        const f = try dir.openFile(s.io, path, .{});
        defer f.close(s.io);
        var buf: [32 * 1024]u8 = undefined;
        var r = f.readerStreaming(s.io, &.{});
        var h: std.crypto.hash.sha2.Sha256 = .init(.{});
        var size: u64 = 0;
        while (true) {
            const n = try r.interface.readSliceShort(&buf);
            h.update(buf[0..n]);
            size += n;
            if (n < buf.len) break;
        }
        return .{ .size = size, .sha256 = std.fmt.bytesToHex(h.finalResult(), .lower) };
    }

    // --- changing ---

    const Home = struct { dir: Dir, lock: Io.File };

    /// Opens the home folder for changes: refuses a folder that isn't ours to
    /// write, keeps a second installer out, and finishes what a killed one
    /// left behind.
    fn openHome(s: *Setup, create: bool) Error!?Home {
        const cwd = Dir.cwd();
        const path = try std.fs.path.resolveAlloc(s.gpa, &.{s.paths.home});
        if (inside(path, s.paths.discord)) return s.refuseHome();
        if (create) if (os.badHome(path)) |why| return s.fail("{s} {s}.", .{ path, why });
        // By where it really leads too, in case of a junction, and before
        // creating anything: the part of the path that exists decides.
        if (absolute(s.gpa, s.io, s.paths.discord)) |discord| {
            var part: ?[]const u8 = path;
            while (part) |p| : (part = std.fs.path.dirname(p)) {
                const real = absolute(s.gpa, s.io, p) catch continue;
                if (inside(real, discord)) return s.refuseHome();
                break;
            }
        } else |_| {}
        if (create and !exists(s.io, cwd, path)) cwd.createDirPath(s.io, path) catch |err|
            return s.fail("Could not create {s}: {t}", .{ s.paths.home, err });
        // Iterable, for finding leftovers.
        var dir = cwd.openDir(s.io, path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return s.fail("Could not open {s}: {t}", .{ s.paths.home, err }),
        };
        errdefer dir.close(s.io);

        const lock = dir.createFile(s.io, ".lock", .{ .lock = .exclusive, .lock_nonblocking = true, .truncate = false }) catch |err| switch (err) {
            error.WouldBlock => return s.fail("Another Helicord installer is running.", .{}),
            else => return s.fail("Could not write to {s}: {t}", .{ s.paths.home, err }),
        };
        errdefer lock.close(s.io);
        try s.cleanUp(dir);
        return .{ .dir = dir, .lock = lock };
    }

    fn refuseHome(s: *Setup) Error {
        return s.fail("{s} is inside Discord's folder. Helicord needs a folder of its own.", .{s.paths.home});
    }

    fn closeHome(s: *Setup, home: Home) void {
        home.lock.close(s.io);
        home.dir.deleteFile(s.io, ".lock") catch {};
        home.dir.close(s.io);
    }

    /// Put back what an interrupted change moved, and remove old work folders.
    /// One that still holds a running installer stays until the next time.
    fn cleanUp(s: *Setup, home: Dir) Error!void {
        var names: std.ArrayList([]const u8) = .empty;
        var it = home.iterate();
        while (it.next(s.io) catch null) |entry| {
            if (entry.kind == .directory and std.mem.startsWith(u8, entry.name, work_prefix))
                try names.append(s.gpa, try s.gpa.dupe(u8, entry.name));
        }
        for (names.items) |name| {
            s.recover(home, name) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return s.fail("An earlier change was interrupted and can't be undone yet ({t}). Quit Discord and try again.", .{err}),
            };
            home.deleteTree(s.io, name) catch {};
        }
    }

    fn recover(s: *Setup, home: Dir, name: []const u8) !void {
        var work = try home.openDir(s.io, name, .{});
        defer work.close(s.io);
        const text = work.readFileAlloc(s.io, journal_name, s.gpa, .limited(max_manifest)) catch |err| switch (err) {
            error.FileNotFound => return, // it had finished, or not started
            else => return err,
        };
        const steps: []const Step = std.json.parseFromSliceLeaky([]const Step, s.gpa, text, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Written before the first move, so half a journal means nothing
            // was moved.
            else => &.{},
        };
        for (steps) |step| if (!validPath(step.path) and !std.mem.eql(u8, step.path, record_name)) return error.BadJournal;
        try s.undo(home, .{ .dir = work, .name = name }, steps);
        try work.deleteFile(s.io, journal_name);
    }

    const Step = struct {
        path: []const u8,
        /// Something is there now, and moves to old\.
        replaces: bool,
        /// Something from new\ takes its place. False for a removal.
        adds: bool,
    };

    /// Move `steps` into place from a filled `work`\new, or put everything back.
    fn commit(s: *Setup, home: Dir, work: Work, steps: []const Step) Error!void {
        const journal = try std.json.Stringify.valueAlloc(s.gpa, steps, .{});
        work.dir.writeFile(s.io, .{ .sub_path = journal_name, .data = journal }) catch |err|
            return s.fail("Could not write to {s}: {t}", .{ s.paths.home, err });

        for (steps, 0..) |step, i| {
            s.move(home, work, step, i) catch |err| {
                if (s.fault) |f| if (f.crash) return s.fail("crashed", .{});
                s.undo(home, work, steps) catch |undo_err| return s.fail(
                    "{s} could not be replaced ({t}), and the old files could not all be put back ({t}). Quit Discord and try again.",
                    .{ step.path, err, undo_err },
                );
                work.dir.deleteFile(s.io, journal_name) catch {};
                return s.fail("{s} could not be replaced ({t}). Nothing was changed. Quit Discord and try again.", .{ step.path, err });
            };
        }
        // The change counts once the journal is gone.
        work.dir.deleteFile(s.io, journal_name) catch |err| {
            s.undo(home, work, steps) catch {};
            return s.fail("Could not finish ({t}). Try again.", .{err});
        };
        for (steps) |step| if (!step.adds) {
            // Fails, as it should, when the folder still has something in it.
            if (std.fs.path.dirnamePosix(step.path)) |parent| home.deleteDir(s.io, parent) catch {};
        };
    }

    fn move(s: *Setup, home: Dir, work: Work, step: Step, i: usize) !void {
        if (step.replaces) {
            const old = try std.mem.concat(s.gpa, u8, &.{ "old/", step.path });
            try work.dir.createDirPath(s.io, std.fs.path.dirnamePosix(old).?);
            try os.rename(s.gpa, s.io, try s.homePath(step.path), try s.workPath(work, "old", step.path));
        }
        // Between the two renames is the worst place to stop.
        if (s.fault) |f| if (f.at_step == i) return error.TestFault;
        if (step.adds) {
            if (std.fs.path.dirnamePosix(step.path)) |parent| try home.createDirPath(s.io, parent);
            try os.rename(s.gpa, s.io, try s.workPath(work, "new", step.path), try s.homePath(step.path));
        }
    }

    /// Works from any point in commit, and can be repeated.
    fn undo(s: *Setup, home: Dir, work: Work, steps: []const Step) !void {
        var i = steps.len;
        while (i > 0) {
            i -= 1;
            const step = steps[i];
            if (step.replaces) {
                // Not in old\: this step never ran, or is already undone.
                os.rename(s.gpa, s.io, try s.workPath(work, "old", step.path), try s.homePath(step.path)) catch |err| switch (err) {
                    error.FileNotFound => {},
                    else => return err,
                };
            } else home.deleteFile(s.io, step.path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
    }

    const Work = struct { dir: Dir, name: []const u8 };

    fn openWork(s: *Setup, home: Dir) Error!Work {
        for (0..100) |n| {
            const name = try std.fmt.allocPrint(s.gpa, work_prefix ++ "{d}", .{n});
            home.createDir(s.io, name, .default_dir) catch |err| switch (err) {
                error.PathAlreadyExists => continue,
                else => return s.fail("Could not write to {s}: {t}", .{ s.paths.home, err }),
            };
            const dir = home.openDir(s.io, name, .{}) catch |err|
                return s.fail("Could not write to {s}: {t}", .{ s.paths.home, err });
            return .{ .dir = dir, .name = name };
        }
        return s.fail("Too many {s}* folders in {s}; delete them.", .{ work_prefix, s.paths.home });
    }

    /// Leaves it alone while a journal says it's still needed.
    fn closeWork(s: *Setup, home: Dir, work: Work) void {
        const needed = exists(s.io, work.dir, journal_name);
        work.dir.close(s.io);
        if (!needed) home.deleteTree(s.io, work.name) catch {};
    }

    fn checkNotInUse(s: *Setup, steps: []const Step) Error!void {
        const self: []const u8 = std.process.executablePathAlloc(s.io, s.gpa) catch "";
        for (steps) |step| {
            if (!step.replaces) continue;
            const path = try s.homePath(step.path);
            // Our own exe is in use by us; Windows lets it be renamed.
            if (std.ascii.eqlIgnoreCase(path, self)) continue;
            if (s.while_running) continue;
            if (os.inUse(s.gpa, path) catch false) return s.fail(
                "{s} is in use. Quit Discord (also from the tray), close any Helicord message and try again. Nothing was changed.",
                .{step.path},
            );
        }
    }

    pub fn install(s: *Setup) Error!void {
        const payload = try s.loadPayload(s.paths.payload, true) orelse return s.fail(
            "No Helicord files next to the installer. Extract the whole archive and run it from there.",
            .{},
        );
        const home = (try s.openHome(true)).?;
        defer s.closeHome(home);
        try s.installFrom(home.dir, payload);
    }

    fn installFrom(s: *Setup, home: Dir, payload: Payload) Error!void {
        const m = payload.manifest;
        // A record we can't read shouldn't block a reinstall, which replaces it.
        const before = s.readRecord(home) catch |err| switch (err) {
            error.Failed => null,
            else => |e| return e,
        };
        const work = try s.openWork(home);
        defer s.closeWork(home, work);

        var steps: std.ArrayList(Step) = .empty;
        for (m.files, payload.sources) |f, src| {
            const there = exists(s.io, home, f.path);
            // An unchanged file is left alone, so a release that only adds a
            // build file installs while Discord runs.
            if (there) if (s.hashFile(home, f.path)) |got| {
                if (std.mem.eql(u8, &got.sha256, f.sha256)) continue;
            } else |_| {};
            const staged = try std.mem.concat(s.gpa, u8, &.{ "new/", f.path });
            Dir.copyFile(Dir.cwd(), src, work.dir, staged, s.io, .{ .make_path = true }) catch |err|
                return s.fail("Could not copy {s}: {t}", .{ f.path, err });
            const got = s.hashFile(work.dir, staged) catch |err|
                return s.fail("Could not read back {s}: {t}", .{ f.path, err });
            if (!std.mem.eql(u8, &got.sha256, f.sha256)) return s.fail("{s} changed while it was being copied. Try again.", .{f.path});
            try steps.append(s.gpa, .{ .path = f.path, .replaces = there, .adds = true });
        }
        // Files an older version had and this one doesn't.
        if (before) |b| for (b.files) |f| {
            const kept = for (m.files) |n| {
                if (std.ascii.eqlIgnoreCase(n.path, f.path)) break true;
            } else false;
            if (!kept and exists(s.io, home, f.path)) try steps.append(s.gpa, .{ .path = f.path, .replaces = true, .adds = false });
        };

        var record = m;
        record.archive = null;
        const text = try std.json.Stringify.valueAlloc(s.gpa, record, .{ .whitespace = .indent_2 });
        work.dir.createDirPath(s.io, "new") catch |err| return s.fail("Could not write to {s}: {t}", .{ s.paths.home, err });
        work.dir.writeFile(s.io, .{ .sub_path = "new/" ++ record_name, .data = text }) catch |err|
            return s.fail("Could not write to {s}: {t}", .{ s.paths.home, err });
        try steps.append(s.gpa, .{ .path = record_name, .replaces = exists(s.io, home, record_name), .adds = true });

        try s.checkNotInUse(steps.items);
        try s.commit(home, work, steps.items);

        s.message = try std.fmt.allocPrint(s.gpa, "Helicord {s} is installed.", .{m.version});
        s.saveDiscord(home);
        if (!linux and s.paths.take_client) if (s.takeClient(payload)) |_| {
            // Discord's own shortcuts do it now.
            if (s.paths.start_menu) |menu| Dir.cwd().deleteFile(s.io, try join(s.gpa, &.{ menu, os.shortcut_name })) catch {};
            return;
        } else |err| switch (err) {
            error.NoClient => {}, // no Discord yet, or one we don't know
            else => s.message = try std.fmt.allocPrint(s.gpa, "{s} Discord.exe could not be replaced ({t}), so start Discord with the Helicord shortcut.", .{ s.message, err }),
        };
        s.writeShortcut() catch {
            s.message = try std.fmt.allocPrint(s.gpa, "{s} The {s} could not be made; start {s}.", .{ s.message, os.menu_text, try s.homePath(os.launcher_name) });
        };
    }

    /// Tell the launcher where the user said Discord is. On Windows it's
    /// always in the same place.
    fn saveDiscord(s: *Setup, home: Dir) void {
        const f = s.paths.found orelse return;
        if (s.paths.chosen) home.writeFile(s.io, .{ .sub_path = finder.saved_name, .data = f.folder }) catch {};
    }

    /// In Discord's folder; "" for the starter.
    fn clientIn(s: *Setup, folder: []const u8) !os.Client {
        return .at(s.gpa, try join(s.gpa, &.{ s.paths.discord, folder }));
    }

    fn takeClient(s: *Setup, payload: Payload) !void {
        // What 0.0.1 did.
        (try s.clientIn("")).giveBack() catch {};
        const all = try s.listPhoenix();
        if (all.len == 0) return error.NoClient;
        const id = all[0].identity orelse return error.NoClient;
        for (payload.builds) |*b| {
            if (b.id.eql(id)) break;
        } else return error.NoClient;
        try (try s.clientIn(all[0].name)).take(try s.homePath(os.launcher_name), try absolute(s.gpa, s.io, s.paths.home));
    }

    fn giveClientsBack(s: *Setup) !void {
        // Every one, since older versions can still be there.
        var lost = false;
        for (try s.listPhoenix()) |ph| (try s.clientIn(ph.name)).giveBack() catch |err| switch (err) {
            error.NoOriginal => lost = true,
            else => return err,
        };
        (try s.clientIn("")).giveBack() catch {};
        if (lost) return error.NoOriginal;
    }

    fn writeShortcut(s: *Setup) !void {
        const menu = s.paths.start_menu orelse return;
        if (inside(menu, s.paths.discord)) return error.ShortcutFailed;
        try Dir.cwd().createDirPath(s.io, menu);
        const home = try absolute(s.gpa, s.io, s.paths.home);
        try os.writeShortcut(
            s.gpa,
            s.io,
            try join(s.gpa, &.{ try absolute(s.gpa, s.io, menu), os.shortcut_name }),
            try join(s.gpa, &.{ home, os.launcher_name }),
            home,
            "Discord with Helicord",
        );
    }

    /// Removes what the record lists. `purge` also removes settings, logs and plugins.
    pub fn uninstall(s: *Setup, purge: bool) Error!void {
        const home = try s.openHome(false) orelse return s.fail("Helicord isn't installed.", .{});
        var note: []const u8 = "";
        {
            defer s.closeHome(home);
            // First, so a Discord.exe that can't be put back keeps what it needs.
            var kept = false;
            if (!linux and s.paths.take_client) s.giveClientsBack() catch |err| switch (err) {
                error.NoOriginal => kept = true,
                else => return s.fail("Discord's own Discord.exe could not be put back ({t}). Nothing was changed. Quit Discord and try again.", .{err}),
            };
            try s.uninstallFrom(home.dir);
            if (kept) note = " Discord's original Discord.exe is gone; reinstall Discord to get it back.";
            // By name, not the whole folder: HELICORD_HOME could be anything.
            if (purge) for ([_][]const u8{ "plugins", settings_name, dont_warn_name, report_name, finder.saved_name, "helicord.log", "launcher.log" }) |name|
                home.dir.deleteTree(s.io, name) catch {};
        }
        if (s.paths.start_menu) |menu|
            Dir.cwd().deleteFile(s.io, try join(s.gpa, &.{ menu, os.shortcut_name })) catch {};
        // Only goes when nothing is left in it.
        Dir.cwd().deleteDir(s.io, s.paths.home) catch {
            s.message = try std.fmt.allocPrint(s.gpa, "Helicord was removed. Other files are still in {s}.{s}", .{ s.paths.home, note });
            return;
        };
        s.message = try std.mem.concat(s.gpa, u8, &.{ "Helicord was removed.", note });
    }

    fn uninstallFrom(s: *Setup, home: Dir) Error!void {
        var steps: std.ArrayList(Step) = .empty;
        if (try s.readRecord(home)) |r| {
            for (r.files) |f| if (exists(s.io, home, f.path))
                try steps.append(s.gpa, .{ .path = f.path, .replaces = true, .adds = false });
            try steps.append(s.gpa, .{ .path = record_name, .replaces = true, .adds = false });
        } else {
            // Installed before there was a record.
            for ([_][]const u8{ os.core_name, os.launcher_name }) |name| if (exists(s.io, home, name))
                try steps.append(s.gpa, .{ .path = name, .replaces = true, .adds = false });
            if (steps.items.len == 0) return s.fail("Helicord isn't installed.", .{});
            if (home.openDir(s.io, "builds", .{ .iterate = true })) |builds| {
                defer builds.close(s.io);
                var it = builds.iterate();
                while (it.next(s.io) catch null) |entry| {
                    if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
                    try steps.append(s.gpa, .{ .path = try std.fmt.allocPrint(s.gpa, "builds/{s}", .{entry.name}), .replaces = true, .adds = false });
                }
            } else |_| {}
        }
        try s.checkNotInUse(steps.items);
        const work = try s.openWork(home);
        defer s.closeWork(home, work);
        try s.commit(home, work, steps.items);
    }

    /// What to say when there's no Discord.
    pub fn notFound(s: *Setup) Error![]const u8 {
        if (linux and !s.paths.chosen) return "Discord Phoenix wasn't found. Say where it is with --discord.";
        return std.fmt.allocPrint(s.gpa, "Discord Phoenix wasn't found in {s}.", .{s.paths.discord});
    }

    // --- updates ---

    /// What the update source offers.
    pub fn check(s: *Setup) Error!Available {
        const source = s.paths.update_source orelse return s.fail("No update location is set.", .{});
        const installed = (try s.status()).installed orelse return s.fail("Helicord isn't installed.", .{});
        const m = try s.parseManifest(try s.fetch(source, max_manifest), source);
        const archive = m.archive orelse return s.fail("{s} doesn't name an archive.", .{source});
        if (!validPath(archive.name) or std.mem.indexOfScalar(u8, archive.name, '/') != null or
            !std.mem.endsWith(u8, archive.name, os.archive_ext) or archive.sha256.len != 64)
            return s.fail("{s} names a bad archive.", .{source});
        const newer = if (std.SemanticVersion.parse(installed)) |have|
            (std.SemanticVersion.parse(m.version) catch unreachable).order(have) == .gt
        else |_|
            true;
        s.message = if (newer)
            try std.fmt.allocPrint(s.gpa, "Helicord {s} is available.", .{m.version})
        else
            "Helicord is up to date.";
        return .{ .manifest = m, .newer = newer };
    }

    /// Download and install what `check` finds, if it's newer. Returns the
    /// version installed, or null if there was nothing to do.
    pub fn update(s: *Setup) Error!?[]const u8 {
        const available = try s.check();
        if (!available.newer) return null;
        const archive = available.manifest.archive.?;
        const source = s.paths.update_source.?;
        // The archive sits next to the manifest.
        const cut = if (std.mem.lastIndexOfAny(u8, source, if (isUrl(source)) "/" else "/\\")) |i| i + 1 else 0;
        const bytes = try s.fetch(try std.mem.concat(s.gpa, u8, &.{ source[0..cut], archive.name }), max_archive);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        if (bytes.len != archive.size or !std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), archive.sha256))
            return s.fail("The download is damaged (its hash doesn't match). Nothing was changed.", .{});

        const home = try s.openHome(false) orelse return s.fail("Helicord isn't installed.", .{});
        defer s.closeHome(home);
        const work = try s.openWork(home.dir);
        defer s.closeWork(home.dir, work);
        os.unpack(s.io, work.dir, bytes) catch |err| return s.fail("Could not unpack {s}: {t}", .{ archive.name, err });
        const folder = archive.name[0 .. archive.name.len - os.archive_ext.len];
        const payload = try s.loadPayload(try join(s.gpa, &.{ s.paths.home, work.name, folder }), true) orelse
            return s.fail("{s} has no Helicord files in it.", .{archive.name});
        if (!std.mem.eql(u8, payload.manifest.version, available.manifest.version))
            return s.fail("{s} holds version {s}, not {s}.", .{ archive.name, payload.manifest.version, available.manifest.version });
        s.while_running = true;
        defer s.while_running = false;
        try s.installFrom(home.dir, payload);
        return payload.manifest.version;
    }

    fn fetch(s: *Setup, source: []const u8, limit: usize) Error![]u8 {
        if (!isUrl(source)) return Dir.cwd().readFileAlloc(s.io, source, s.gpa, .limited(limit)) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => s.fail("Could not read {s}: {t}", .{ source, err }),
        };
        return os.download(s.gpa, s.io, s.env, source, user_agent, limit) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.NotHttps => s.fail("Updates are only downloaded over https.", .{}),
            else => s.fail("Could not download {s}: {t}", .{ source, err }),
        };
    }

    pub fn launch(s: *Setup) Error!void {
        const exe = try s.homePath(os.launcher_name);
        Dir.cwd().access(s.io, exe, .{}) catch return s.fail("Helicord isn't installed.", .{});
        os.start(s.gpa, s.io, exe, s.paths.home) catch return s.fail("Could not start {s}.", .{exe});
        s.message = "Starting Discord.";
    }

    fn workPath(s: *Setup, work: Work, sub: []const u8, rel: []const u8) Error![]const u8 {
        return s.homePath(try join(s.gpa, &.{ work.name, sub, rel }));
    }

    fn homePath(s: *Setup, rel: []const u8) Error![]const u8 {
        const path = try join(s.gpa, &.{ s.paths.home, rel });
        if (!linux) std.mem.replaceScalar(u8, path, '/', '\\');
        return path;
    }
};

fn join(gpa: Allocator, parts: []const []const u8) Allocator.Error![]u8 {
    return std.fs.path.join(gpa, parts);
}

fn absolute(gpa: Allocator, io: Io, path: []const u8) ![]const u8 {
    return Dir.cwd().realPathFileAlloc(io, path, gpa);
}

fn exists(io: Io, dir: Dir, path: []const u8) bool {
    return if (dir.access(io, path, .{})) |_| true else |_| false;
}

fn isUrl(source: []const u8) bool {
    return std.mem.indexOf(u8, source, "://") != null;
}

/// A path a manifest may name: relative, plain, and not one of the user's.
fn validPath(path: []const u8) bool {
    if (path.len == 0 or path.len > 200) return false;
    for (path) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '-', '_', '/', '+' => {},
        else => return false,
    };
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        // Covers "", ".", ".." and our own work folders. Windows drops a
        // trailing dot, so "x." would name another file.
        if (part.len == 0 or part[0] == '.' or part[part.len - 1] == '.') return false;
    }
    if (std.ascii.startsWithIgnoreCase(path, "plugins/")) return false;
    if (std.ascii.endsWithIgnoreCase(path, ".log")) return false;
    for ([_][]const u8{ record_name, settings_name, dont_warn_name, report_name, finder.saved_name }) |name| if (std.ascii.eqlIgnoreCase(path, name)) return false;
    return true;
}

/// Whether `path` is `parent` or below it.
fn inside(path: []const u8, parent: []const u8) bool {
    if (parent.len == 0) return false;
    var a = std.mem.tokenizeAny(u8, path, "/\\");
    var b = std.mem.tokenizeAny(u8, parent, "/\\");
    while (b.next()) |want| {
        const got = a.next() orelse return false;
        if (!std.ascii.eqlIgnoreCase(got, want)) return false;
    }
    return true;
}

fn samePath(a: []const u8, b: []const u8) bool {
    return inside(a, b) and inside(b, a);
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

test {
    _ = os;
    _ = @import("setup_test.zig");
}

test "validPath" {
    for ([_][]const u8{ "helicord.dll", "builds/2.0.101321.toml", "licenses/frida-gum.txt" }) |p| try std.testing.expect(validPath(p));
    for ([_][]const u8{ "", "/x", "../x", "a/../b", "a//b", "C:/x", "a\\b", "plugins/x.dll", "Plugins/x.dll", "helicord.log", "installed.json", "settings.json", "dont-warn.txt", "update.json", ".update-0/x", "x." }) |p|
        try std.testing.expect(!validPath(p));
}

test "inside" {
    try std.testing.expect(inside("C:\\a\\Discord\\helicord", "c:/a/discord"));
    try std.testing.expect(inside("C:\\a\\Discord", "C:\\a\\Discord\\"));
    try std.testing.expect(!inside("C:\\a\\Discord2", "C:\\a\\Discord"));
    try std.testing.expect(!inside("C:\\a", "C:\\a\\Discord"));
}
