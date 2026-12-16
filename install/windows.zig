//! What the installer needs from Windows: names and folders, is a file in use,
//! the Start menu shortcut, an HTTPS download, and starting the launcher.
//! linux.zig has the same names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Map = std.process.Environ.Map;

pub const core_name = "helicord.dll";
pub const launcher_name = "helicord-launcher.exe";
pub const installer_names = [_][]const u8{ "helicord-install.exe", "helicord-setup.exe" };
pub const shortcut_name = "Helicord.lnk";
pub const archive_ext = ".zip";
pub const built_core = core_name;
pub const menu_text = "Start menu shortcut";
pub const no_folders = "APPDATA or LOCALAPPDATA is not set";

pub const Places = struct { home: []const u8, start_menu: []const u8 };

/// APPDATA is used for the Start menu too, rather than asking the shell, so
/// that a test that redirects it can't reach the real one.
pub fn places(gpa: Allocator, env: *const Map) !Places {
    const roaming = env.get("APPDATA") orelse return error.NoHome;
    return .{
        .home = try std.fs.path.join(gpa, &.{ roaming, "helicord" }),
        .start_menu = try std.fs.path.join(gpa, &.{ roaming, "Microsoft", "Windows", "Start Menu", "Programs" }),
    };
}

pub fn badHome(_: []const u8) ?[]const u8 {
    return null;
}

const BOOL = std.os.windows.BOOL;
const DWORD = u32;
const HANDLE = *anyopaque;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, sa: ?*anyopaque, disposition: DWORD, flags: DWORD, template: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmdline: ?[*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: DWORD, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *std.os.windows.STARTUPINFOW, pi: *[4]usize) callconv(.winapi) BOOL;

const INVALID_HANDLE: usize = std.math.maxInt(usize);

fn wide(gpa: Allocator, s: []const u8) ![:0]u16 {
    return std.unicode.wtf8ToWtf16LeAllocZ(gpa, s);
}

/// Whether something keeps `path` from being replaced. A DLL that's loaded can
/// still be renamed, so a rename succeeding says nothing; opening it for
/// writing is what fails.
pub fn inUse(gpa: Allocator, path: []const u8) !bool {
    const GENERIC_WRITE = 0x40000000;
    const DELETE = 0x00010000;
    const h = CreateFileW(try wide(gpa, path), GENERIC_WRITE | DELETE, 7, null, 3, 0, null);
    if (@intFromPtr(h) == INVALID_HANDLE) return switch (GetLastError()) {
        2, 3 => false, // not there
        else => true,
    };
    _ = CloseHandle(h);
    return false;
}

extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: [*:0]const u16, flags: DWORD) callconv(.winapi) BOOL;

/// Rename, replacing what's there. Not Dir.rename, which opens the file in a
/// way that fails for a running exe; the installer has to move its own.
pub fn rename(gpa: Allocator, _: Io, from: []const u8, to: []const u8) !void {
    if (MoveFileExW(try wide(gpa, from), try wide(gpa, to), 1) != .FALSE) return;
    return switch (GetLastError()) {
        2, 3 => error.FileNotFound,
        5 => error.AccessDenied,
        32, 33 => error.FileBusy,
        else => error.RenameFailed,
    };
}

pub fn start(gpa: Allocator, _: Io, exe: []const u8, cwd: []const u8) !void {
    var si = std.mem.zeroes(std.os.windows.STARTUPINFOW);
    si.cb = @sizeOf(std.os.windows.STARTUPINFOW);
    var pi: [4]usize = undefined;
    if (CreateProcessW(try wide(gpa, exe), null, null, null, .FALSE, 0, null, try wide(gpa, cwd), &si, &pi) == .FALSE)
        return error.StartFailed;
    _ = CloseHandle(@ptrFromInt(pi[0]));
    _ = CloseHandle(@ptrFromInt(pi[1]));
}

// --- Discord.exe ---

/// The Discord.exe in a folder, and our launcher in its place. Discord's starter, in the folder
/// above, runs phoenix-<version>\\Discord.exe whichever way Discord is started, so that's the one to
/// take: ours runs the client, renamed, beside it (launcher/windows.zig). A new version comes in a
/// new folder, without us; installing again takes that one too.
///
/// Not the starter itself, which 0.0.1 took: Discord's updater puts it back within a minute.
pub const Client = struct {
    gpa: Allocator,
    exe: []const u8,
    original: []const u8,

    pub const State = enum { missing, discords, ours };

    pub fn at(gpa: Allocator, folder: []const u8) !Client {
        return .{
            .gpa = gpa,
            .exe = try std.fs.path.join(gpa, &.{ folder, "Discord.exe" }),
            .original = try std.fs.path.join(gpa, &.{ folder, original_name }),
        };
    }

    pub fn state(s: Client) !State {
        if (!try isThere(s.gpa, s.exe)) return .missing;
        return if (try isOurs(s.gpa, s.exe)) .ours else .discords;
    }

    /// Put a copy of `launcher` in its place, which finds the rest of us in `home`.
    pub fn take(s: Client, launcher: []const u8, home: []const u8) !void {
        const now = try s.state();
        // Half taken over: an installer that died, or someone deleted it.
        const discords = if (now == .discords) s.exe else s.original;
        if (!try isThere(s.gpa, discords) or try isOurs(s.gpa, discords)) return error.NoClient;

        const new = try std.mem.concat(s.gpa, u8, &.{ s.original, ".new" });
        if (CopyFileW(try wide(s.gpa, launcher), try wide(s.gpa, new), .FALSE) == .FALSE) return error.CopyFailed;
        errdefer _ = DeleteFileW(wide(s.gpa, new) catch unreachable);
        try addHome(s.gpa, new, home);
        switch (now) {
            // In one call, so there's always a Discord.exe.
            .discords => if (ReplaceFileW(try wide(s.gpa, s.exe), try wide(s.gpa, new), try wide(s.gpa, s.original), 0, null, null) == .FALSE) return error.ReplaceFailed,
            .ours => if (ReplaceFileW(try wide(s.gpa, s.exe), try wide(s.gpa, new), null, 0, null, null) == .FALSE) return error.ReplaceFailed,
            .missing => try rename(s.gpa, undefined, new, s.exe),
        }
    }

    /// Discord's own back in its place.
    pub fn giveBack(s: Client) !void {
        const there = try isThere(s.gpa, s.original);
        switch (try s.state()) {
            // Discord did it already; left to clean up is only the old one.
            .discords => if (there) {
                _ = DeleteFileW(try wide(s.gpa, s.original));
            },
            .missing => if (there) try rename(s.gpa, undefined, s.original, s.exe),
            .ours => {
                if (!there) return error.NoOriginal;
                try rename(s.gpa, undefined, s.original, s.exe);
            },
        }
    }
};

const HMODULE = *anyopaque;
extern "kernel32" fn GetFileAttributesW(path: [*:0]const u16) callconv(.winapi) DWORD;
extern "kernel32" fn CopyFileW(from: [*:0]const u16, to: [*:0]const u16, fail_if_there: BOOL) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFileW(path: [*:0]const u16) callconv(.winapi) BOOL;
extern "kernel32" fn ReplaceFileW(replaced: [*:0]const u16, replacement: [*:0]const u16, backup: ?[*:0]const u16, flags: DWORD, a: ?*anyopaque, b: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn LoadLibraryExW(path: [*:0]const u16, file: ?HANDLE, flags: DWORD) callconv(.winapi) ?HMODULE;
extern "kernel32" fn FreeLibrary(module: HMODULE) callconv(.winapi) BOOL;
extern "kernel32" fn FindResourceW(module: ?HMODULE, name: [*:0]const u16, kind: usize) callconv(.winapi) ?HANDLE;
extern "kernel32" fn BeginUpdateResourceW(path: [*:0]const u16, delete_old: BOOL) callconv(.winapi) ?HANDLE;
extern "kernel32" fn UpdateResourceW(update: HANDLE, kind: usize, name: usize, lang: u16, data: ?[*]const u8, size: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn EndUpdateResourceW(update: HANDLE, discard: BOOL) callconv(.winapi) BOOL;

const our_resource = L("HELICORD");
const RT_RCDATA = 10;
pub const original_name = "Discord.original.exe";

fn isThere(gpa: Allocator, path: []const u8) !bool {
    return GetFileAttributesW(try wide(gpa, path)) != std.math.maxInt(DWORD);
}

fn openResources(gpa: Allocator, path: []const u8) !?HMODULE {
    return LoadLibraryExW(try wide(gpa, path), null, 2); // LOAD_LIBRARY_AS_DATAFILE
}

fn isOurs(gpa: Allocator, path: []const u8) !bool {
    const module = try openResources(gpa, path) orelse return false;
    defer _ = FreeLibrary(module);
    return FindResourceW(module, our_resource, RT_RCDATA) != null;
}

/// How the launcher knows what it is, and where the rest of us is.
fn addHome(gpa: Allocator, exe: []const u8, home: []const u8) !void {
    const update = BeginUpdateResourceW(try wide(gpa, exe), .FALSE) orelse return error.UpdateFailed;
    const ok = UpdateResourceW(update, RT_RCDATA, @intFromPtr(our_resource), 0, home.ptr, @intCast(home.len)) != .FALSE;
    if (EndUpdateResourceW(update, if (ok) .FALSE else .TRUE) == .FALSE or !ok) return error.UpdateFailed;
}

// --- shortcut ---

const GUID = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
const CLSID_ShellLink: GUID = .{ .a = 0x00021401, .b = 0, .c = 0, .d = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
const IID_IShellLinkW: GUID = .{ .a = 0x000214F9, .b = 0, .c = 0, .d = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
const IID_IPersistFile: GUID = .{ .a = 0x0000010B, .b = 0, .c = 0, .d = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };

extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: DWORD) callconv(.winapi) i32;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "ole32" fn CoCreateInstance(clsid: *const GUID, outer: ?*anyopaque, ctx: DWORD, iid: *const GUID, out: *?*Com) callconv(.winapi) i32;

/// Any COM object: a pointer to its vtable. Slots are called by index, so
/// only the handful of methods used here need a signature.
const Com = extern struct {
    vtable: [*]const *const anyopaque,

    fn call(c: *Com, slot: usize, comptime Args: type, args: Args) i32 {
        const f = @typeInfo(Args).@"struct".field_types;
        return switch (f.len) {
            0 => @as(*const fn (*Com) callconv(.winapi) i32, @ptrCast(c.vtable[slot]))(c),
            1 => @as(*const fn (*Com, f[0]) callconv(.winapi) i32, @ptrCast(c.vtable[slot]))(c, args[0]),
            2 => @as(*const fn (*Com, f[0], f[1]) callconv(.winapi) i32, @ptrCast(c.vtable[slot]))(c, args[0], args[1]),
            else => comptime unreachable,
        };
    }

    fn release(c: *Com) void {
        _ = c.call(2, struct {}, .{});
    }
};

const Str = struct { [*:0]const u16 };

pub fn writeShortcut(gpa: Allocator, _: Io, link: []const u8, target: []const u8, cwd: []const u8, description: []const u8) !void {
    const init = CoInitializeEx(null, 2); // apartment threaded
    defer if (init >= 0) CoUninitialize();
    var link_obj: ?*Com = null;
    if (CoCreateInstance(&CLSID_ShellLink, null, 1, &IID_IShellLinkW, &link_obj) < 0) return error.ShortcutFailed;
    const shell_link = link_obj orelse return error.ShortcutFailed;
    defer shell_link.release();
    // IShellLinkW: 7 SetDescription, 9 SetWorkingDirectory, 20 SetPath.
    if (shell_link.call(20, Str, .{try wide(gpa, target)}) < 0) return error.ShortcutFailed;
    if (shell_link.call(9, Str, .{try wide(gpa, cwd)}) < 0) return error.ShortcutFailed;
    if (shell_link.call(7, Str, .{try wide(gpa, description)}) < 0) return error.ShortcutFailed;
    var file_obj: ?*Com = null;
    if (shell_link.call(0, struct { *const GUID, *?*Com }, .{ &IID_IPersistFile, &file_obj }) < 0) return error.ShortcutFailed;
    const file = file_obj orelse return error.ShortcutFailed;
    defer file.release();
    // IPersistFile: 6 Save.
    if (file.call(6, struct { [*:0]const u16, BOOL }, .{ try wide(gpa, link), .TRUE }) < 0) return error.ShortcutFailed;
}

// --- download ---

// WinHTTP rather than std.http: it uses the system's proxy settings and
// certificate store, and refuses a redirect from https to http.
extern "winhttp" fn WinHttpOpen(agent: [*:0]const u16, access: DWORD, proxy: ?[*:0]const u16, bypass: ?[*:0]const u16, flags: DWORD) callconv(.winapi) ?HANDLE;
extern "winhttp" fn WinHttpConnect(session: HANDLE, server: [*:0]const u16, port: u16, reserved: DWORD) callconv(.winapi) ?HANDLE;
extern "winhttp" fn WinHttpOpenRequest(connection: HANDLE, verb: [*:0]const u16, object: [*:0]const u16, version: ?[*:0]const u16, referrer: ?[*:0]const u16, accept: ?*const ?[*:0]const u16, flags: DWORD) callconv(.winapi) ?HANDLE;
extern "winhttp" fn WinHttpSendRequest(request: HANDLE, headers: ?[*:0]const u16, headers_len: DWORD, optional: ?*anyopaque, optional_len: DWORD, total: DWORD, context: usize) callconv(.winapi) BOOL;
extern "winhttp" fn WinHttpReceiveResponse(request: HANDLE, reserved: ?*anyopaque) callconv(.winapi) BOOL;
extern "winhttp" fn WinHttpQueryHeaders(request: HANDLE, info: DWORD, name: ?[*:0]const u16, buf: ?*anyopaque, len: *DWORD, index: ?*DWORD) callconv(.winapi) BOOL;
extern "winhttp" fn WinHttpReadData(request: HANDLE, buf: [*]u8, len: DWORD, read: *DWORD) callconv(.winapi) BOOL;
extern "winhttp" fn WinHttpSetTimeouts(h: HANDLE, resolve: c_int, connect: c_int, send: c_int, receive: c_int) callconv(.winapi) BOOL;
extern "winhttp" fn WinHttpCloseHandle(h: HANDLE) callconv(.winapi) BOOL;

/// WinHTTP finds the proxy by itself.
pub fn download(gpa: Allocator, _: Io, _: ?*const Map, url: []const u8, user_agent: []const u8, limit: usize) ![]u8 {
    const uri = std.Uri.parse(url) catch return error.BadUrl;
    var host_buf: [255]u8 = undefined;
    const raw_host = uri.host orelse return error.BadUrl;
    const host = raw_host.toRaw(&host_buf) catch return error.BadUrl;
    const tls = std.ascii.eqlIgnoreCase(uri.scheme, "https");
    // The hashes come from the same place as the files, so plain http would
    // let anyone on the network swap both. Loopback is for testing.
    if (!tls and !(std.ascii.eqlIgnoreCase(uri.scheme, "http") and
        (std.mem.eql(u8, host, "127.0.0.1") or std.mem.eql(u8, host, "localhost")))) return error.NotHttps;

    const authority = std.mem.indexOf(u8, url, "://").? + 3;
    const path = if (std.mem.indexOfScalarPos(u8, url, authority, '/')) |i| url[i..] else "/";
    const default_port: u16 = if (tls) 443 else 80;

    // Access type 4: the system's automatic proxy settings.
    const session = WinHttpOpen(try wide(gpa, user_agent), 4, null, null, 0) orelse return error.DownloadFailed;
    defer _ = WinHttpCloseHandle(session);
    _ = WinHttpSetTimeouts(session, 15_000, 15_000, 30_000, 30_000);
    const connection = WinHttpConnect(session, try wide(gpa, host), uri.port orelse default_port, 0) orelse return error.DownloadFailed;
    defer _ = WinHttpCloseHandle(connection);
    const WINHTTP_FLAG_SECURE = 0x00800000;
    const request = WinHttpOpenRequest(connection, L("GET"), try wide(gpa, path), null, null, null, if (tls) WINHTTP_FLAG_SECURE else 0) orelse return error.DownloadFailed;
    defer _ = WinHttpCloseHandle(request);
    if (WinHttpSendRequest(request, null, 0, null, 0, 0, 0) == .FALSE) return error.DownloadFailed;
    if (WinHttpReceiveResponse(request, null) == .FALSE) return error.DownloadFailed;

    var code: DWORD = 0;
    var code_len: DWORD = @sizeOf(DWORD);
    // Status code, as a number.
    if (WinHttpQueryHeaders(request, 19 | 0x20000000, null, &code, &code_len, null) == .FALSE) return error.DownloadFailed;
    if (code == 404) return error.NotFound;
    if (code != 200) return error.DownloadFailed;

    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    while (true) {
        try body.ensureUnusedCapacity(gpa, 64 * 1024);
        const room = body.unusedCapacitySlice();
        var n: DWORD = 0;
        if (WinHttpReadData(request, room.ptr, @intCast(@min(room.len, 1 << 20)), &n) == .FALSE) return error.DownloadFailed;
        if (n == 0) return body.toOwnedSlice(gpa);
        body.items.len += n;
        if (body.items.len > limit) return error.TooLarge;
    }
}

pub fn unpack(io: Io, dest: Io.Dir, bytes: []const u8) !void {
    try dest.writeFile(io, .{ .sub_path = "download.zip", .data = bytes });
    const f = try dest.openFile(io, "download.zip", .{});
    defer f.close(io);
    var buf: [16 * 1024]u8 = undefined;
    var r = f.reader(io, &buf);
    try std.zip.extract(dest, &r, .{});
}

/// Keep `path` open the way a loaded DLL is: readable, not writable.
pub fn holdForTest(gpa: Allocator, path: []const u8) !HANDLE {
    const h = CreateFileW(try wide(gpa, path), 0x80000000, 1, null, 3, 0, null);
    return if (@intFromPtr(h) == INVALID_HANDLE) error.OpenFailed else h;
}

pub fn releaseForTest(h: HANDLE) void {
    _ = CloseHandle(h);
}
