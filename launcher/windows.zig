//! Windows: start Discord suspended, load the core with LoadLibraryW on a
//! remote thread, run `woycord_init` on another, then resume Discord. The same
//! thing `frida --spawn` does. Phoenix only loads its imports from System32
//! (DependentLoadFlags 0x800), so a DLL next to the exe is never picked up.

const std = @import("std");
const pe = @import("pe");
const root = @import("root");
const log = root.log;
const Io = std.Io;
const Dir = std.Io.Dir;

const BOOL = std.os.windows.BOOL;
const DWORD = u32;
const HANDLE = *anyopaque;
const HMODULE = *anyopaque;
const WCHAR = u16;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const ProcessInformation = extern struct {
    process: HANDLE,
    thread: HANDLE,
    pid: DWORD,
    tid: DWORD,
};

extern "kernel32" fn CreateProcessW(app: ?[*:0]const WCHAR, cmdline: ?[*:0]WCHAR, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: DWORD, env: ?*anyopaque, cwd: ?[*:0]const WCHAR, si: *std.os.windows.STARTUPINFOW, pi: *ProcessInformation) callconv(.winapi) BOOL;
extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]const WCHAR;
extern "kernel32" fn ResumeThread(thread: HANDLE) callconv(.winapi) DWORD;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn VirtualAllocEx(process: HANDLE, addr: ?*anyopaque, size: usize, kind: DWORD, protect: DWORD) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn VirtualFreeEx(process: HANDLE, addr: *anyopaque, size: usize, kind: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn WriteProcessMemory(process: HANDLE, addr: *anyopaque, buf: *const anyopaque, size: usize, written: ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn CreateRemoteThread(process: HANDLE, sa: ?*anyopaque, stack: usize, start: *const anyopaque, param: ?*anyopaque, flags: DWORD, tid: ?*DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeThread(thread: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetExitCodeProcess(process: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetStdHandle(which: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetHandleInformation(h: HANDLE, mask: DWORD, flags: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const WCHAR) callconv(.winapi) ?HMODULE;
extern "kernel32" fn GetProcAddress(module: HMODULE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn K32EnumProcessModulesEx(process: HANDLE, modules: [*]HMODULE, cb: DWORD, needed: *DWORD, filter: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn K32GetModuleFileNameExW(process: HANDLE, module: ?HMODULE, buf: [*]WCHAR, size: DWORD) callconv(.winapi) DWORD;

const CREATE_SUSPENDED = 0x4;
const MEM_COMMIT = 0x1000;
const MEM_RESERVE = 0x2000;
const MEM_RELEASE = 0x8000;
const PAGE_READWRITE = 0x04;
const WAIT_OBJECT_0 = 0;
const LIST_MODULES_64BIT = 0x2;
const STARTF_USESTDHANDLES = 0x100;
const HANDLE_FLAG_INHERIT = 0x1;
const STD_OUTPUT_HANDLE: DWORD = @bitCast(@as(i32, -11));
const STD_ERROR_HANDLE: DWORD = @bitCast(@as(i32, -12));
const INFINITE: DWORD = 0xffffffff;
/// Generous: LoadLibrary here also runs Discord's process initialization.
const remote_timeout_ms = 30_000;

/// Start `exe` in `folder`, passing our own arguments through. With `dll`, load
/// it and run its `woycord_init` before Discord's main thread starts. If that
/// fails, Discord still starts, without woycord.
pub fn launch(io: Io, gpa: std.mem.Allocator, exe: []const u8, folder: []const u8, dll: ?[]const u8) !void {
    var pi: ProcessInformation = undefined;
    try spawn(gpa, exe, folder, dll != null, &pi);
    defer {
        _ = CloseHandle(pi.thread);
        _ = CloseHandle(pi.process);
    }
    const path = dll orelse return;
    log("started Discord suspended (pid {d})", .{pi.pid});
    if (loadCore(io, gpa, pi.process, path)) {
        log("woycord loaded and initialized", .{});
    } else |err| {
        log("woycord not loaded ({t}), Discord continues without it", .{err});
    }
    if (ResumeThread(pi.thread) == std.math.maxInt(DWORD)) log("ResumeThread failed: {d}", .{GetLastError()});
    if (root.dev) waitForExit(pi.process);
}

extern "kernel32" fn OpenProcess(access: DWORD, inherit: BOOL, pid: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const WCHAR, value: ?[*:0]const WCHAR) callconv(.winapi) BOOL;

/// Wait up to 30 s for `pid` to exit, and keep the variable that asked for
/// it away from Discord.
pub fn waitForPid(pid: u32) void {
    _ = SetEnvironmentVariableW(L("WOYCORD_WAIT_PID"), null);
    const h = OpenProcess(0x00100000, .FALSE, pid) orelse return; // SYNCHRONIZE
    defer _ = CloseHandle(h);
    if (WaitForSingleObject(h, 30_000) != WAIT_OBJECT_0) log("process {d} still running after 30 s, starting anyway", .{pid});
}

/// Dev mode: stay attached until Discord exits, then say how.
fn waitForExit(process: HANDLE) void {
    log("dev mode: waiting for Discord to exit", .{});
    _ = WaitForSingleObject(process, INFINITE);
    var code: DWORD = 0;
    _ = GetExitCodeProcess(process, &code);
    log("Discord exited with code 0x{x}", .{code});
}

fn spawn(gpa: std.mem.Allocator, exe: []const u8, folder: []const u8, suspended: bool, pi: *ProcessInformation) !void {
    const exe_w = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, exe);
    const cwd_w = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, folder);

    // "<exe>" followed by our own arguments, untouched.
    var cmd: std.ArrayList(WCHAR) = .empty;
    try cmd.append(gpa, '"');
    try cmd.appendSlice(gpa, exe_w);
    try cmd.append(gpa, '"');
    const rest = argsAfterProgram(std.mem.span(GetCommandLineW()));
    if (rest.len > 0) {
        try cmd.append(gpa, ' ');
        try cmd.appendSlice(gpa, rest);
    }
    const cmd_z = try cmd.toOwnedSliceSentinel(gpa, 0);

    var si = std.mem.zeroes(std.os.windows.STARTUPINFOW);
    si.cb = @sizeOf(std.os.windows.STARTUPINFOW);
    // Dev mode: Discord writes to our stdout and stderr.
    var inherit: BOOL = .FALSE;
    if (root.dev) {
        const out = GetStdHandle(STD_OUTPUT_HANDLE);
        const err = GetStdHandle(STD_ERROR_HANDLE);
        if (out != null and err != null) {
            _ = SetHandleInformation(out.?, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
            _ = SetHandleInformation(err.?, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
            si.dwFlags = STARTF_USESTDHANDLES;
            si.hStdOutput = out;
            si.hStdError = err;
            inherit = .TRUE;
        } else log("dev mode: no stdout/stderr to share", .{});
    }
    if (CreateProcessW(exe_w, cmd_z, null, null, inherit, if (suspended) CREATE_SUSPENDED else 0, null, cwd_w, &si, pi) == .FALSE) {
        log("could not start {s}: error {d}", .{ exe, GetLastError() });
        return error.SpawnFailed;
    }
}

/// The command line minus its first argument, using the same quoting rule as
/// CommandLineToArgvW for argv[0]: quoted up to the next quote, or up to a space.
fn argsAfterProgram(line: []const WCHAR) []const WCHAR {
    var i: usize = 0;
    if (line.len > 0 and line[0] == '"') {
        i = 1;
        while (i < line.len and line[i] != '"') i += 1;
        if (i < line.len) i += 1;
    } else {
        while (i < line.len and line[i] != ' ' and line[i] != '\t') i += 1;
    }
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
    return line[i..];
}

fn loadCore(io: Io, gpa: std.mem.Allocator, process: HANDLE, dll: []const u8) !void {
    // Find woycord_init in the file first, so a broken dll never gets loaded.
    const bytes = Dir.cwd().readFileAlloc(io, dll, gpa, .limited(64 << 20)) catch |err| {
        log("could not read {s}: {t}", .{ dll, err });
        return error.NoCore;
    };
    var img = pe.Image.parse(gpa, bytes, false) catch return error.BadCore;
    const init_rva = img.exportRva("woycord_init") orelse return error.NoInitExport;

    // kernel32 is mapped at the same address in every process of this boot.
    const kernel32 = GetModuleHandleW(L("kernel32.dll")) orelse return error.NoKernel32;
    const load_library = GetProcAddress(kernel32, "LoadLibraryW") orelse return error.NoKernel32;

    const dll_w = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, dll);
    const size = (dll_w.len + 1) * 2;
    const remote = VirtualAllocEx(process, null, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE) orelse return error.AllocFailed;
    defer _ = VirtualFreeEx(process, remote, 0, MEM_RELEASE);
    if (WriteProcessMemory(process, remote, dll_w.ptr, size, null) == .FALSE) return error.WriteFailed;

    // The exit code is the HMODULE cut to 32 bits: only good for a null check.
    if (try runRemote(process, load_library, remote) == 0) return error.LoadLibraryFailed;
    const base = findModule(process, dll_w) orelse return error.ModuleNotFound;

    const init_fn: *const anyopaque = @ptrFromInt(@intFromPtr(base) + init_rva);
    const code = try runRemote(process, init_fn, null);
    if (code != 0) {
        log("woycord_init returned {d}", .{code});
        return error.InitFailed;
    }
}

fn runRemote(process: HANDLE, start: *const anyopaque, param: ?*anyopaque) !DWORD {
    const thread = CreateRemoteThread(process, null, 0, start, param, 0, null) orelse {
        log("CreateRemoteThread failed: error {d}", .{GetLastError()});
        return error.RemoteThreadFailed;
    };
    defer _ = CloseHandle(thread);
    if (WaitForSingleObject(thread, remote_timeout_ms) != WAIT_OBJECT_0) return error.RemoteThreadTimeout;
    var code: DWORD = 0;
    if (GetExitCodeThread(thread, &code) == .FALSE) return error.RemoteThreadFailed;
    return code;
}

fn findModule(process: HANDLE, path: []const WCHAR) ?HMODULE {
    var modules: [1024]HMODULE = undefined;
    var needed: DWORD = 0;
    if (K32EnumProcessModulesEx(process, &modules, @sizeOf(@TypeOf(modules)), &needed, LIST_MODULES_64BIT) == .FALSE) return null;
    const count = @min(needed / @sizeOf(HMODULE), modules.len);
    for (modules[0..count]) |m| {
        var buf: [1024]WCHAR = undefined;
        const n = K32GetModuleFileNameExW(process, m, &buf, buf.len);
        if (n == path.len and eqlIgnoreCase(buf[0..n], path)) return m;
    }
    return null;
}

fn eqlIgnoreCase(a: []const WCHAR, b: []const WCHAR) bool {
    for (a, b) |x, y| {
        const lx = if (x < 128) std.ascii.toLower(@intCast(x)) else x;
        const ly = if (y < 128) std.ascii.toLower(@intCast(y)) else y;
        if (lx != ly) return false;
    }
    return true;
}

test "argsAfterProgram" {
    try std.testing.expectEqualSlices(u16, L("--a b"), argsAfterProgram(L("\"C:\\x y\\l.exe\"  --a b")));
    try std.testing.expectEqualSlices(u16, L("--a"), argsAfterProgram(L("l.exe --a")));
    try std.testing.expectEqualSlices(u16, L(""), argsAfterProgram(L("l.exe")));
}

