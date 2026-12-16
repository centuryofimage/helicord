//! What the installer needs from Linux; windows.zig has the same names.

const std = @import("std");
const finder = @import("find_discord");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const Map = std.process.Environ.Map;

pub const core_name = "libhelicord.so";
pub const launcher_name = "helicord-launcher";
pub const installer_names = [_][]const u8{ "helicord-install", "helicord-setup" };
pub const shortcut_name = "helicord.desktop";
pub const archive_ext = ".tar.gz";
/// Where zig build leaves the core, from zig-out/bin.
pub const built_core = "../lib/" ++ core_name;
pub const menu_text = "menu entry";
pub const no_folders = "HOME is not set";

/// Discord's packages start the client itself, so there's nothing to take the place of.
pub const Starter = void;

pub const Places = struct { home: []const u8, start_menu: []const u8 };

pub fn places(gpa: Allocator, env: *const Map) !Places {
    const data = env.get("XDG_DATA_HOME") orelse
        try std.fs.path.join(gpa, &.{ env.get("HOME") orelse return error.NoHome, ".local/share" });
    return .{
        .home = try std.fs.path.join(gpa, &.{ data, "helicord" }),
        .start_menu = try std.fs.path.join(gpa, &.{ data, "applications" }),
    };
}

/// Why Helicord can't be in `path`, if it can't. LD_PRELOAD separates paths
/// with both of these, and has no way to escape them.
pub fn badHome(path: []const u8) ?[]const u8 {
    return if (std.mem.findAny(u8, path, " :") != null) "has a space or a colon in its path, and Linux can't load Helicord from there" else null;
}

/// Replacing a file that's running or loaded is fine: whoever has it open
/// keeps the old one.
pub fn inUse(_: Allocator, _: []const u8) !bool {
    return false;
}

pub fn rename(_: Allocator, io: Io, from: []const u8, to: []const u8) !void {
    return Dir.rename(Dir.cwd(), from, Dir.cwd(), to, io);
}

pub fn start(_: Allocator, io: Io, exe: []const u8, cwd: []const u8) !void {
    // A process group of its own, so Ctrl+C in a terminal doesn't end Discord too.
    _ = try std.process.spawn(io, .{ .argv = &.{exe}, .cwd = .{ .path = cwd }, .stdin = .ignore, .pgid = 0 });
}

pub fn writeShortcut(gpa: Allocator, io: Io, link: []const u8, target: []const u8, _: []const u8, description: []const u8) !void {
    const text = try std.fmt.allocPrint(gpa,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Helicord
        \\Comment={s}
        \\Exec={s}
        \\Icon=discord
        \\Terminal=false
        \\Categories=Network;InstantMessaging;
        \\
    , .{ description, try execArg(gpa, target) });
    try Dir.cwd().writeFile(io, .{ .sub_path = link, .data = text });
}

/// One argument of a desktop file's Exec: quoted for it, then escaped again as
/// every string in the file is.
fn execArg(gpa: Allocator, arg: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(gpa, '"');
    for (arg) |c| switch (c) {
        '\\' => try out.appendSlice(gpa, "\\\\\\\\"),
        '"', '`', '$' => try out.appendSlice(gpa, &.{ '\\', '\\', c }),
        '%' => try out.appendSlice(gpa, "%%"),
        else => try out.append(gpa, c),
    };
    try out.append(gpa, '"');
    return out.items;
}

test "execArg" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("\"/home/a/b\"", try execArg(arena.allocator(), "/home/a/b"));
    try std.testing.expectEqualStrings("\"/a\\\\$b%%\"", try execArg(arena.allocator(), "/a$b%"));
}

pub fn download(gpa: Allocator, io: Io, env: ?*const Map, url: []const u8, user_agent: []const u8, limit: usize) ![]u8 {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    if (env) |e| try client.initDefaultProxies(gpa, e);

    // Redirects by hand: std would follow one to plain http.
    var at = url;
    for (0..5) |_| {
        const uri = std.Uri.parse(at) catch return error.BadUrl;
        var host_buf: [255]u8 = undefined;
        const host = (uri.host orelse return error.BadUrl).toRaw(&host_buf) catch return error.BadUrl;
        // The hashes come from the same place as the files, so plain http would
        // let anyone on the network swap both. Loopback is for testing.
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "https") and !(std.ascii.eqlIgnoreCase(uri.scheme, "http") and
            (std.mem.eql(u8, host, "127.0.0.1") or std.mem.eql(u8, host, "localhost")))) return error.NotHttps;

        var req = try client.request(.GET, uri, .{
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{ .user_agent = .{ .override = user_agent }, .accept_encoding = .{ .override = "identity" } },
        });
        defer req.deinit();
        try req.sendBodiless();
        var response = try req.receiveHead(&.{});
        if (response.head.status.class() == .redirect) {
            at = try gpa.dupe(u8, response.head.location orelse return error.DownloadFailed);
            continue;
        }
        if (response.head.status == .not_found) return error.NotFound;
        if (response.head.status != .ok) return error.DownloadFailed;
        var buf: [16 * 1024]u8 = undefined;
        return response.reader(&buf).allocRemaining(gpa, .limited(limit)) catch |err| switch (err) {
            error.StreamTooLong => error.TooLarge,
            else => |e| e,
        };
    }
    return error.DownloadFailed;
}

/// tar, because it keeps which files can be run.
pub fn unpack(io: Io, dest: Dir, bytes: []const u8) !void {
    var in: Io.Reader = .fixed(bytes);
    const window = try std.heap.smp_allocator.alloc(u8, std.compress.flate.max_window_len);
    defer std.heap.smp_allocator.free(window);
    var gz: std.compress.flate.Decompress = .init(&in, .gzip, window);
    try std.tar.extract(io, dest, &gz.reader, .{});
}
