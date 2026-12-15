//! Files beside woycord.dll (%APPDATA%\woycord when installed): the only
//! place the core reads or writes. Windows calls; other platforms get their
//! own version of this file.

const std = @import("std");

const WCHAR = u16;
const HANDLE = *anyopaque;
const BOOL = std.os.windows.BOOL;
const L = std.unicode.utf8ToUtf16LeStringLiteral;
extern "kernel32" fn GetModuleHandleExW(flags: u32, address: ?*const anyopaque, module: *?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]WCHAR, size: u32) callconv(.winapi) u32;
extern "kernel32" fn CreateFileW(name: [*:0]const WCHAR, access: u32, share: u32, sa: ?*anyopaque, disposition: u32, flags: u32, template: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn ReadFile(file: HANDLE, buf: [*]u8, len: u32, read: *u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(file: HANDLE, buf: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetFileSizeEx(file: HANDLE, size: *i64) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFileW(name: [*:0]const WCHAR) callconv(.winapi) BOOL;
extern "kernel32" fn MoveFileExW(from: [*:0]const WCHAR, to: [*:0]const WCHAR, flags: u32) callconv(.winapi) BOOL;

const GENERIC_READ = 0x8000_0000;
const GENERIC_WRITE = 0x4000_0000;
const FILE_SHARE_READ = 1;
const CREATE_ALWAYS = 2;
const OPEN_EXISTING = 3;
const MOVEFILE_REPLACE_EXISTING = 1;
const MOVEFILE_WRITE_THROUGH = 8;
const INVALID: HANDLE = @ptrFromInt(std.math.maxInt(usize));

/// `name` in woycord.dll's folder.
pub fn beside(buf: *[600]WCHAR, name: []const u8) ?[*:0]const WCHAR {
    var me: ?*anyopaque = null;
    if (GetModuleHandleExW(0x4 | 0x2, @ptrCast(&exists), &me) == .FALSE) return null;
    const n = GetModuleFileNameW(me, buf, 520);
    if (n == 0 or n >= 520 or name.len > 60) return null;
    const slash = std.mem.lastIndexOfScalar(WCHAR, buf[0..n], '\\') orelse return null;
    // File names of ours are ASCII.
    for (name, 0..) |c, i| buf[slash + 1 + i] = c;
    buf[slash + 1 + name.len] = 0;
    return @ptrCast(buf);
}

pub fn exists(name: [*:0]const u8) callconv(.c) bool {
    var path: [600]WCHAR = undefined;
    const f = CreateFileW(beside(&path, std.mem.span(name)) orelse return false, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, 0, null);
    if (f == INVALID) return false;
    _ = CloseHandle(f);
    return true;
}

/// The whole file, or null if it isn't there or is larger than `max`.
pub fn read(gpa: std.mem.Allocator, name: []const u8, max: usize) ?[]u8 {
    var path: [600]WCHAR = undefined;
    const f = CreateFileW(beside(&path, name) orelse return null, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, 0, null);
    if (f == INVALID) return null;
    defer _ = CloseHandle(f);
    var size: i64 = 0;
    if (GetFileSizeEx(f, &size) == .FALSE or size < 0 or size > max) return null;
    const out = gpa.alloc(u8, @intCast(size)) catch return null;
    var got: u32 = 0;
    if (ReadFile(f, out.ptr, @intCast(out.len), &got, null) == .FALSE or got != out.len) {
        gpa.free(out);
        return null;
    }
    return out;
}

pub fn remove(name: []const u8) void {
    var path: [600]WCHAR = undefined;
    _ = DeleteFileW(beside(&path, name) orelse return);
}

/// Replace the file in one step: write `<name>.tmp`, then rename it over, so
/// a crash halfway leaves the old one.
pub fn write(name: []const u8, data: []const u8) bool {
    var tmp_name: [80]u8 = undefined;
    const tmp = std.fmt.bufPrint(&tmp_name, "{s}.tmp", .{name}) catch return false;
    var from_buf: [600]WCHAR = undefined;
    var to_buf: [600]WCHAR = undefined;
    const from = beside(&from_buf, tmp) orelse return false;
    const to = beside(&to_buf, name) orelse return false;
    const f = CreateFileW(from, GENERIC_WRITE, 0, null, CREATE_ALWAYS, 0, null);
    if (f == INVALID) return false;
    var written: u32 = 0;
    const ok = WriteFile(f, data.ptr, @intCast(data.len), &written, null) != .FALSE and written == data.len;
    _ = CloseHandle(f);
    return ok and MoveFileExW(from, to, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != .FALSE;
}
