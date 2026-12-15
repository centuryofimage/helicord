//! woycord.log, next to woycord.dll. One line per call, written straight
//! through, so a crash right after a log call still leaves the line on disk.
//!
//! Windows only so far; the OS calls are kept to this file and hook.zig.

const std = @import("std");

const WCHAR = u16;
const HANDLE = *anyopaque;
extern "kernel32" fn GetModuleHandleExW(flags: u32, address: ?*const anyopaque, module: *?*anyopaque) callconv(.winapi) std.os.windows.BOOL;
extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]WCHAR, size: u32) callconv(.winapi) u32;
extern "kernel32" fn CreateFileW(name: [*:0]const WCHAR, access: u32, share: u32, sa: ?*anyopaque, disposition: u32, flags: u32, template: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn WriteFile(file: HANDLE, buf: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) std.os.windows.BOOL;
extern "kernel32" fn GetFileSizeEx(file: HANDLE, size: *i64) callconv(.winapi) std.os.windows.BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) std.os.windows.BOOL;
extern "kernel32" fn GetLocalTime(t: *SystemTime) callconv(.winapi) void;
extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const WCHAR, buf: ?[*]WCHAR, size: u32) callconv(.winapi) u32;

const SystemTime = extern struct { year: u16, month: u16, weekday: u16, day: u16, hour: u16, minute: u16, second: u16, ms: u16 };

const FROM_ADDRESS = 0x4;
const UNCHANGED_REFCOUNT = 0x2;
const FILE_APPEND_DATA = 0x4;
const SYNCHRONIZE = 0x100000;
const FILE_SHARE_READ = 0x1;
const FILE_SHARE_WRITE = 0x2;
const OPEN_ALWAYS = 4;
const CREATE_ALWAYS = 2;
const INVALID: HANDLE = @ptrFromInt(std.math.maxInt(usize));

var file: ?HANDLE = null;
/// With WOYCORD_DEV set, lines also go to stderr, which `woycord-launcher`
/// in dev mode shares with its terminal.
var mirror: ?HANDLE = null;
const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));
var lock: std.atomic.Value(bool) = .init(false);

/// Open the log. Starts it over once it passes 1 MB.
pub fn open() void {
    var me: ?*anyopaque = null;
    if (GetModuleHandleExW(FROM_ADDRESS | UNCHANGED_REFCOUNT, @ptrCast(&open), &me) == .FALSE) return;
    var path: [600]WCHAR = undefined;
    const n = GetModuleFileNameW(me, &path, 520);
    if (n == 0 or n >= 520) return;
    const slash = std.mem.lastIndexOfScalar(WCHAR, path[0..n], '\\') orelse return;
    const name = std.unicode.utf8ToUtf16LeStringLiteral("woycord.log");
    @memcpy(path[slash + 1 ..][0..name.len], name);
    path[slash + 1 + name.len] = 0;

    // FILE_APPEND_DATA alone, so every write goes to the end. GENERIC_WRITE
    // would include FILE_WRITE_DATA, and writes would start at offset 0.
    var f = CreateFileW(@ptrCast(&path), FILE_APPEND_DATA | SYNCHRONIZE, FILE_SHARE_READ | FILE_SHARE_WRITE, null, OPEN_ALWAYS, 0, null);
    if (f == INVALID) return;
    var size: i64 = 0;
    if (GetFileSizeEx(f, &size) != .FALSE and size > 1 << 20) {
        _ = CloseHandle(f);
        f = CreateFileW(@ptrCast(&path), FILE_APPEND_DATA | SYNCHRONIZE, FILE_SHARE_READ | FILE_SHARE_WRITE, null, CREATE_ALWAYS, 0, null);
        if (f == INVALID) return;
    }
    file = f;
    if (GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("WOYCORD_DEV"), null, 0) != 0) {
        if (GetStdHandle(STD_ERROR_HANDLE)) |h| {
            if (h != INVALID) mirror = h;
        }
    }
}

/// WOYCORD_DEV is set: dev-only features (inspect.zig) turn on.
pub fn dev() bool {
    return mirror != null;
}

pub fn close() void {
    if (file) |f| _ = CloseHandle(f);
    file = null;
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    const f = file orelse return;
    var buf: [1024]u8 = undefined;
    var t: SystemTime = undefined;
    GetLocalTime(&t);
    const line = std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} " ++ fmt ++ "\r\n", .{ t.hour, t.minute, t.second, t.ms } ++ args) catch return;
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    defer lock.store(false, .release);
    var written: u32 = 0;
    _ = WriteFile(f, line.ptr, @intCast(line.len), &written, null);
    if (mirror) |m| {
        _ = WriteFile(m, "woycord ", 8, &written, null);
        _ = WriteFile(m, line.ptr, @intCast(line.len), &written, null);
    }
}
