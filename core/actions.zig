//! What the Woycord page's buttons do. Windows calls; other platforms get
//! their own versions of these three.

const std = @import("std");
const log = @import("log.zig");

const WCHAR = u16;
const BOOL = std.os.windows.BOOL;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

extern "kernel32" fn GetModuleHandleExW(flags: u32, address: ?*const anyopaque, module: *?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]WCHAR, size: u32) callconv(.winapi) u32;
extern "kernel32" fn CreateDirectoryW(path: [*:0]const WCHAR, sa: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const WCHAR, value: ?[*:0]const WCHAR) callconv(.winapi) BOOL;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn CreateProcessW(app: ?[*:0]const WCHAR, cmdline: ?[*:0]WCHAR, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: u32, env: ?*anyopaque, cwd: ?[*:0]const WCHAR, si: *std.os.windows.STARTUPINFOW, pi: *[4]usize) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: usize) callconv(.winapi) BOOL;
extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;
extern "shell32" fn ShellExecuteW(hwnd: ?*anyopaque, op: ?[*:0]const WCHAR, file: [*:0]const WCHAR, params: ?[*:0]const WCHAR, dir: ?[*:0]const WCHAR, show: c_int) callconv(.winapi) usize;

const SW_SHOWNORMAL = 1;

/// `woycord.dll`'s folder followed by `name`, null-terminated, in `buf`.
fn besideDll(buf: *[600]WCHAR, comptime name: []const u8) ?[:0]WCHAR {
    // The module is found by an address inside it: a plain function's. A
    // generic one (like this, with its comptime parameter) has none.
    var me: ?*anyopaque = null;
    if (GetModuleHandleExW(0x4 | 0x2, @ptrCast(&openLog), &me) == .FALSE) {
        log.info("actions: could not find woycord.dll's module", .{});
        return null;
    }
    const n = GetModuleFileNameW(me, buf, 520);
    if (n == 0 or n >= 520) return null;
    const slash = std.mem.lastIndexOfScalar(WCHAR, buf[0..n], '\\') orelse return null;
    const w = L(name);
    @memcpy(buf[slash + 1 ..][0..w.len], w);
    buf[slash + 1 + w.len] = 0;
    return buf[0 .. slash + 1 + w.len :0];
}

fn open(path: [*:0]const WCHAR) void {
    const rc = ShellExecuteW(null, L("open"), path, null, null, SW_SHOWNORMAL);
    if (rc <= 32) log.info("actions: could not open a path (ShellExecute {d})", .{rc});
}

pub fn openLog() void {
    var buf: [600]WCHAR = undefined;
    open(besideDll(&buf, "woycord.log") orelse return);
}

pub fn openPlugins() void {
    var buf: [600]WCHAR = undefined;
    const path = besideDll(&buf, "plugins") orelse return;
    _ = CreateDirectoryW(path, null);
    open(path);
}

/// Start the launcher, which waits for this process to exit (WOYCORD_WAIT_PID)
/// before starting Discord again, then exit.
pub fn restart() void {
    var buf: [600]WCHAR = undefined;
    const exe = besideDll(&buf, "woycord-launcher.exe") orelse return;
    var pid_buf: [16]u8 = undefined;
    const pid = std.fmt.bufPrint(&pid_buf, "{d}", .{GetCurrentProcessId()}) catch return;
    var pid_w: [16:0]WCHAR = @splat(0);
    for (pid, 0..) |c, i| pid_w[i] = c;
    _ = SetEnvironmentVariableW(L("WOYCORD_WAIT_PID"), &pid_w);

    var si = std.mem.zeroes(std.os.windows.STARTUPINFOW);
    si.cb = @sizeOf(std.os.windows.STARTUPINFOW);
    var pi: [4]usize = undefined;
    if (CreateProcessW(exe, null, null, null, .FALSE, 0, null, null, &si, &pi) == .FALSE) {
        _ = SetEnvironmentVariableW(L("WOYCORD_WAIT_PID"), null);
        log.info("actions: could not start the launcher, not restarting", .{});
        return;
    }
    _ = CloseHandle(pi[0]);
    _ = CloseHandle(pi[1]);
    log.info("actions: restarting Discord", .{});
    ExitProcess(0);
}
