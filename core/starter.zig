//! Windows: the core inside Discord's starter, the small Discord.exe that picks a client and
//! starts it. It does one thing there: when the starter creates a process, hold it and hand it to
//! our launcher (launcher/windows.zig), which loads the core into it or leaves it alone.

const std = @import("std");
const hook = @import("hook.zig");
const log = @import("log.zig");

const BOOL = std.os.windows.BOOL;
const HANDLE = *anyopaque;
const Info = extern struct { process: HANDLE, thread: HANDLE, pid: u32, tid: u32 };

/// From the launcher; the same struct is in launcher/windows.zig. The handles are the starter's.
pub const Link = extern struct {
    launcher: HANDLE,
    /// Set by us: there's a process in the mailbox.
    ready: HANDLE,
    /// Set by the launcher: done with it.
    done: HANDLE,
    /// Two handles of the launcher's, in its memory: the process and its first thread.
    mailbox: usize,
};

extern "kernel32" fn GetModuleHandleA(name: [*:0]const u8) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetProcAddress(module: HANDLE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn DuplicateHandle(from: HANDLE, h: HANDLE, to: HANDLE, out: *?HANDLE, access: u32, inherit: BOOL, options: u32) callconv(.winapi) BOOL;
extern "kernel32" fn WriteProcessMemory(process: HANDLE, addr: usize, buf: *const anyopaque, size: usize, written: ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn SetEvent(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForMultipleObjects(n: u32, handles: [*]const HANDLE, all: BOOL, ms: u32) callconv(.winapi) u32;
extern "kernel32" fn ResumeThread(thread: HANDLE) callconv(.winapi) u32;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn SetLastError(code: u32) callconv(.winapi) void;

const create_suspended = 0x4;
const same_access = 0x2;

const CreateProcess = fn (?[*:0]const u16, ?[*:0]u16, ?*anyopaque, ?*anyopaque, BOOL, u32, ?*anyopaque, ?[*:0]const u16, *anyopaque, *Info) callconv(.winapi) BOOL;

var original: *const CreateProcess = undefined;
var link: Link = undefined;

pub fn start(from: *const Link) u32 {
    link = from.*;
    const kernel32 = GetModuleHandleA("kernel32.dll") orelse return 2;
    const target = GetProcAddress(kernel32, "CreateProcessW") orelse return 2;
    hook.init();
    original = @ptrFromInt(hook.replace(@intFromPtr(target), &createProcess) catch return 3);
    return 0;
}

fn createProcess(app: ?[*:0]const u16, cmd: ?[*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: u32, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *anyopaque, pi: *Info) callconv(.winapi) BOOL {
    const ok = original(app, cmd, pa, ta, inherit, flags | create_suspended, env, cwd, si, pi);
    if (ok == .FALSE) return ok;
    const last = GetLastError();
    hand(pi) catch |err| log.info("starter: the launcher didn't get process {d} ({t})", .{ pi.pid, err });
    // Whatever happened, the client has to run.
    if (flags & create_suspended == 0) _ = ResumeThread(pi.thread);
    SetLastError(last);
    return ok;
}

fn hand(pi: *const Info) !void {
    var theirs: [2]?HANDLE = undefined;
    for ([_]HANDLE{ pi.process, pi.thread }, &theirs) |h, *out|
        if (DuplicateHandle(GetCurrentProcess(), h, link.launcher, out, 0, .FALSE, same_access) == .FALSE) return error.DuplicateHandle;
    if (WriteProcessMemory(link.launcher, link.mailbox, &theirs, @sizeOf(@TypeOf(theirs)), null) == .FALSE) return error.WriteProcessMemory;
    if (SetEvent(link.ready) == .FALSE) return error.SetEvent;
    // Or the launcher died. Loading takes a second at most; its own limits are 30 s a step.
    const which = WaitForMultipleObjects(2, &.{ link.done, link.launcher }, .FALSE, 90_000);
    if (which != 0) return error.NoAnswer;
}
