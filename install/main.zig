//! helicord-install: the command line over setup.zig. helicord-setup
//! (install/gui) is the same thing with a window.

const std = @import("std");
const setup = @import("setup.zig");
const Io = std.Io;

const usage =
    \\usage: helicord-install <command> [options]
    \\
    \\  status       what's installed, and whether this Discord build is supported
    \\  install      install Helicord, or replace the installed version
    \\  uninstall    remove it; settings, logs and plugins stay
    \\  check        see whether there's a newer version
    \\  update       download and install it
    \\
    \\  --purge              uninstall: remove settings, logs and plugins too
    \\  --report             check, update: for the copy this exe is in, and write how it
    \\                       went to update.json there
    \\  --from <url|path>    check, update: the release's .json file
    \\  --home <dir>         where Helicord goes (%APPDATA%\helicord, ~/.local/share/helicord)
    \\  --payload <dir>      the release folder (where this exe is)
    \\  --start-menu <dir>   where the shortcut goes
    \\  --discord <dir>      where Discord is (%LOCALAPPDATA%\Discord; searched for on Linux)
    \\
    \\HELICORD_HOME, HELICORD_PAYLOAD, HELICORD_START_MENU, HELICORD_DISCORD and
    \\HELICORD_UPDATE_URL do the same. With another home, the shortcut is only
    \\made if its folder is given too.
    \\
;

const Command = enum { status, install, uninstall, check, update };

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);

    var buf: [4096]u8 = undefined;
    // Streaming: a positional writer starts at 0 when stdout is a shared file.
    var file_writer: Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &file_writer.interface;

    const code = try run(gpa, io, init.environ_map, args, out);
    try out.flush();
    if (code != 0) std.process.exit(code);
}

fn run(gpa: std.mem.Allocator, io: Io, env: *std.process.Environ.Map, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    if (args.len < 2) return badUsage(out);
    const command = std.meta.stringToEnum(Command, args[1]) orelse return badUsage(out);

    // An option is the same as its variable, so the rules are in one place.
    const options = [_]struct { []const u8, []const u8 }{
        .{ "--from", "HELICORD_UPDATE_URL" },
        .{ "--home", "HELICORD_HOME" },
        .{ "--payload", "HELICORD_PAYLOAD" },
        .{ "--start-menu", "HELICORD_START_MENU" },
        .{ "--discord", "HELICORD_DISCORD" },
    };
    var purge = false;
    var report = false;
    var i: usize = 2;
    next: while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--purge") and command == .uninstall) {
            purge = true;
            continue;
        }
        if (std.mem.eql(u8, args[i], "--report") and (command == .check or command == .update)) {
            report = true;
            try env.put("HELICORD_HOME", try std.process.executableDirPathAlloc(io, gpa));
            continue;
        }
        for (options) |o| if (std.mem.eql(u8, args[i], o[0]) and i + 1 < args.len) {
            i += 1;
            try env.put(o[1], args[i]);
            continue :next;
        };
        return badUsage(out);
    }

    const paths = setup.Paths.fromEnv(gpa, io, env) catch |err| switch (err) {
        error.NoHome => {
            try out.writeAll(setup.os.no_folders ++ "\n");
            return 1;
        },
        else => return err,
    };
    var s: setup.Setup = .{ .gpa = gpa, .io = io, .paths = paths, .env = env };
    var outcome: Report = .{ .state = .current };
    const result = switch (command) {
        .status => status(&s, out),
        .install => s.install(),
        .uninstall => s.uninstall(purge),
        .check => if (s.check()) |a| {
            if (a.newer) outcome = .{ .state = .available, .version = a.manifest.version };
        } else |err| err,
        .update => if (s.update()) |v| {
            if (v) |new| outcome = .{ .state = .installed, .version = new };
        } else |err| err,
    };
    var code: u8 = 0;
    result catch |err| switch (err) {
        error.Failed => code = 1,
        else => return err,
    };
    if (report) {
        if (code != 0) outcome.state = .failed;
        outcome.message = s.message;
        writeReport(gpa, io, paths.home, outcome) catch return 1;
    }
    if (s.message.len > 0) try out.print("{s}\n", .{s.message});
    if (code == 0 and (command == .install or command == .update)) {
        const st = s.status() catch return code;
        if (st.phoenix.len == 0)
            try out.print("{s}\n", .{try s.notFound()})
        else if (!st.phoenix[0].supported)
            try out.print("Discord {s} isn't supported yet, so it will start without Helicord.\n", .{st.phoenix[0].version});
    }
    return code;
}

/// What core/updates.zig and the launcher read.
const Report = struct {
    state: enum { current, available, installed, failed },
    version: []const u8 = "",
    message: []const u8 = "",
};

/// Renamed into place, so nobody reads half of one.
fn writeReport(gpa: std.mem.Allocator, io: Io, home: []const u8, r: Report) !void {
    const path = try std.fs.path.join(gpa, &.{ home, setup.report_name });
    const tmp = try std.mem.concat(gpa, u8, &.{ path, ".tmp" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = try std.json.Stringify.valueAlloc(gpa, r, .{}) });
    try setup.os.rename(gpa, io, tmp, path);
}

fn badUsage(out: *Io.Writer) !u8 {
    try out.writeAll(usage);
    return 2;
}

fn status(s: *setup.Setup, out: *Io.Writer) !void {
    const st = try s.status();
    if (st.phoenix.len == 0) try out.print("{s}\n", .{try s.notFound()});
    for (st.phoenix, 0..) |p, i| try out.print("Discord {s}: {s}{s}\n", .{
        p.version,
        if (p.supported) "supported" else "not supported",
        if (i == 0) "" else " (older)",
    });
    if (st.installed) |v| {
        try out.print("Installed: {s} in {s}\n", .{ if (v.len > 0) v else "unknown version", s.paths.home });
        if (st.damaged > 0) try out.print("{d} installed files are missing or changed; install again to fix that\n", .{st.damaged});
        if (st.displaced) try out.writeAll("Discord starts without it, after an update. Install again to fix that\n");
    } else try out.writeAll("Installed: no\n");
    if (st.payload) |p| {
        try out.print("This installer: {s}, for Discord", .{p.manifest.version});
        for (p.builds) |*b| try out.print(" {s}", .{b.versionStr()});
        try out.writeByte('\n');
    } else try out.writeAll("This installer: no release files next to it\n");
}
