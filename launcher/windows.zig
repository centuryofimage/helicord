//! Windows: start Discord suspended, load the core with LoadLibraryW on a
//! remote thread, run `helicord_init` on another, then resume Discord. The same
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

/// Start Discord, passing our own arguments through. With `dll`, load
/// it and run its `helicord_init` before Discord's main thread starts. If that
/// fails, Discord still starts, without helicord.
pub fn launch(init: std.process.Init, discord: root.Discord, dll: ?[]const u8) !Child {
    const io = init.io;
    const gpa = init.arena.allocator();
    var pi: ProcessInformation = undefined;
    try spawn(gpa, discord.exe, discord.folder, dll != null, &pi);
    defer _ = CloseHandle(pi.thread);
    var child: Child = .{ .process = pi.process };
    const path = dll orelse return child;
    log("started Discord suspended (pid {d})", .{pi.pid});
    if (loadCore(io, gpa, pi.process, path, "helicord_init", null)) {
        log("helicord loaded and initialized", .{});
        child.loaded = true;
    } else |err| {
        log("helicord not loaded ({t}), Discord continues without it", .{err});
    }
    if (ResumeThread(pi.thread) == std.math.maxInt(DWORD)) log("ResumeThread failed: {d}", .{GetLastError()});
    return child;
}

pub const core_name = "helicord.dll";

/// In %LOCALAPPDATA%\Discord, next to the copy of us that took its name (install/windows.zig).
pub const original_name = "Discord.original.exe";

/// Set when this exe is the copy that took the place of Discord's starter: the installer put the
/// path of Helicord's folder in it.
pub fn starterHome(gpa: std.mem.Allocator) ?[]const u8 {
    const found = FindResourceW(null, L("HELICORD"), 10) orelse return null;
    const data = LockResource(LoadResource(null, found) orelse return null) orelse return null;
    return gpa.dupe(u8, data[0..SizeofResource(null, found)]) catch null;
}

extern "kernel32" fn FindResourceW(module: ?HMODULE, name: [*:0]const WCHAR, kind: usize) callconv(.winapi) ?HANDLE;
extern "kernel32" fn LoadResource(module: ?HMODULE, found: HANDLE) callconv(.winapi) ?HANDLE;
extern "kernel32" fn LockResource(h: HANDLE) callconv(.winapi) ?[*]const u8;
extern "kernel32" fn SizeofResource(module: ?HMODULE, found: HANDLE) callconv(.winapi) DWORD;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn DuplicateHandle(from: HANDLE, h: HANDLE, to: HANDLE, out: *?HANDLE, access: DWORD, inherit: BOOL, options: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn CreateEventW(sa: ?*anyopaque, manual: BOOL, set: BOOL, name: ?[*:0]const WCHAR) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetEvent(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForMultipleObjects(n: DWORD, handles: [*]const HANDLE, all: BOOL, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn QueryFullProcessImageNameW(process: HANDLE, flags: DWORD, buf: [*]WCHAR, size: *DWORD) callconv(.winapi) BOOL;

/// What the core needs to hand us the processes the starter creates (core/starter.zig).
const Link = extern struct { launcher: HANDLE, ready: HANDLE, done: HANDLE, mailbox: usize };

/// Run Discord's own starter, which picks the client and its version, and let `seen` decide about
/// what it starts: `wants(Discord) ?[]const u8` is the core to load into it, `loaded()` says it
/// worked. Returns the starter's exit code: Discord's updater starts it too, and may look.
pub fn runStarter(init: std.process.Init, folder: []const u8, dll: ?[]const u8, seen: anytype) !u32 {
    const gpa = init.arena.allocator();
    const exe = try std.fs.path.join(gpa, &.{ folder, original_name });
    var pi: ProcessInformation = undefined;
    try spawn(gpa, exe, folder, dll != null, &pi);
    defer _ = CloseHandle(pi.process);
    defer _ = CloseHandle(pi.thread);

    // The core writes to it from the starter.
    var mailbox: [2]usize align(8) = @splat(0);
    if (dll) |path| {
        const link = hookStarter(init.io, gpa, pi.process, path, &mailbox);
        if (ResumeThread(pi.thread) == std.math.maxInt(DWORD)) log("ResumeThread failed: {d}", .{GetLastError()});
        if (link) |events| {
            while (WaitForMultipleObjects(2, &.{ events.ready, pi.process }, .FALSE, INFINITE) == WAIT_OBJECT_0) {
                const client: HANDLE = @ptrFromInt(@as(*volatile usize, &mailbox[0]).*);
                const thread: HANDLE = @ptrFromInt(@as(*volatile usize, &mailbox[1]).*);
                defer _ = CloseHandle(client);
                defer _ = CloseHandle(thread);
                // The starter resumes it after this, whatever comes of it.
                defer _ = SetEvent(events.done);
                const discord = describe(gpa, client) catch continue;
                const core = seen.wants(discord) orelse continue;
                if (loadCore(init.io, gpa, client, core, "helicord_init", null)) {
                    log("helicord loaded and initialized", .{});
                    seen.loaded();
                } else |err| log("helicord not loaded ({t}), Discord continues without it", .{err});
            }
        } else |err| log("could not follow Discord's starter ({t}), Discord runs without helicord", .{err});
    }
    _ = WaitForSingleObject(pi.process, INFINITE);
    var code: DWORD = 0;
    _ = GetExitCodeProcess(pi.process, &code);
    return code;
}

const Events = struct { ready: HANDLE, done: HANDLE };

fn hookStarter(io: Io, gpa: std.mem.Allocator, starter: HANDLE, dll: []const u8, mailbox: *[2]usize) !Events {
    const ours: Events = .{
        .ready = CreateEventW(null, .FALSE, .FALSE, null) orelse return error.CreateEvent,
        .done = CreateEventW(null, .FALSE, .FALSE, null) orelse return error.CreateEvent,
    };
    var theirs: [3]?HANDLE = undefined;
    // SYNCHRONIZE, PROCESS_DUP_HANDLE, PROCESS_VM_OPERATION and PROCESS_VM_WRITE.
    const access = [_]DWORD{ 0x00100000 | 0x40 | 0x8 | 0x20, 0x2, 0x00100000 };
    for ([_]HANDLE{ GetCurrentProcess(), ours.ready, ours.done }, access, &theirs) |h, rights, *out|
        if (DuplicateHandle(GetCurrentProcess(), h, starter, out, rights, .FALSE, 0) == .FALSE) return error.DuplicateHandle;
    const link: Link = .{ .launcher = theirs[0].?, .ready = theirs[1].?, .done = theirs[2].?, .mailbox = @intFromPtr(mailbox) };
    try loadCore(io, gpa, starter, dll, "helicord_starter", std.mem.asBytes(&link));
    return ours;
}

/// Phoenix is phoenix-<version>\Discord.exe; anything else has no version.
fn describe(gpa: std.mem.Allocator, process: HANDLE) !root.Discord {
    var buf: [1024]WCHAR = undefined;
    var n: DWORD = buf.len;
    if (QueryFullProcessImageNameW(process, 0, &buf, &n) == .FALSE) return error.NoName;
    const exe = try std.unicode.wtf16LeToWtf8Alloc(gpa, buf[0..n]);
    const folder = std.fs.path.dirname(exe) orelse return error.NoName;
    const name = std.fs.path.basename(folder);
    return .{ .exe = exe, .folder = folder, .version = if (std.mem.startsWith(u8, name, "phoenix-")) name["phoenix-".len..] else null };
}

/// The newest %LOCALAPPDATA%\Discord\phoenix-<version>\Discord.exe.
pub fn find(io: Io, gpa: std.mem.Allocator, env: *const std.process.Environ.Map, _: []const u8) !root.Discord {
    const local = env.get("LOCALAPPDATA") orelse return error.NoLocalAppData;
    return newest(io, gpa, try std.fs.path.join(gpa, &.{ local, "Discord" }));
}

/// The newest Phoenix in Discord's folder `discord`.
pub fn newest(io: Io, gpa: std.mem.Allocator, discord: []const u8) !root.Discord {
    const folder = try newestPhoenix(io, gpa, discord);
    return .{
        .exe = try std.fs.path.join(gpa, &.{ folder, "Discord.exe" }),
        .folder = folder,
        .version = std.fs.path.basename(folder)["phoenix-".len..],
    };
}

/// The phoenix-<version> folder with the highest version.
fn newestPhoenix(io: Io, gpa: std.mem.Allocator, discord: []const u8) ![]const u8 {
    var dir = try Dir.cwd().openDir(io, discord, .{ .iterate = true });
    defer dir.close(io);
    var best: ?[]const u8 = null;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, "phoenix-")) continue;
        if (best == null or newer(entry.name["phoenix-".len..], best.?["phoenix-".len..]))
            best = try gpa.dupe(u8, entry.name);
    }
    return std.fs.path.join(gpa, &.{ discord, best orelse return error.FileNotFound });
}

fn newer(a: []const u8, b: []const u8) bool {
    var ia = std.mem.splitScalar(u8, a, '.');
    var ib = std.mem.splitScalar(u8, b, '.');
    while (true) {
        const pa = ia.next();
        const pb = ib.next();
        if (pa == null or pb == null) return pb == null and pa != null;
        const na = std.fmt.parseInt(u64, pa.?, 10) catch 0;
        const nb = std.fmt.parseInt(u64, pb.?, 10) catch 0;
        if (na != nb) return na > nb;
    }
}

extern "kernel32" fn OpenProcess(access: DWORD, inherit: BOOL, pid: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const WCHAR, value: ?[*:0]const WCHAR) callconv(.winapi) BOOL;

/// Wait up to 30 s for `pid` to exit, and keep the variable that asked for
/// it away from Discord.
pub fn waitForPid(_: Io, pid: u32) void {
    _ = SetEnvironmentVariableW(L("HELICORD_WAIT_PID"), null);
    const h = OpenProcess(0x00100000, .FALSE, pid) orelse return; // SYNCHRONIZE
    defer _ = CloseHandle(h);
    if (WaitForSingleObject(h, 30_000) != WAIT_OBJECT_0) log("process {d} still running after 30 s, starting anyway", .{pid});
}

pub const Child = struct {
    process: HANDLE,
    /// The core is in it and said it's fine.
    loaded: bool = false,

    /// Dev mode: stay attached until Discord exits, then say how.
    pub fn waitForExit(c: *Child) void {
        log("dev mode: waiting for Discord to exit", .{});
        _ = WaitForSingleObject(c.process, INFINITE);
        var code: DWORD = 0;
        _ = GetExitCodeProcess(c.process, &code);
        log("Discord exited with code 0x{x}", .{code});
    }
};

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

/// Load the core into `process` and run its export `entry` there, with a copy of `arg`.
fn loadCore(io: Io, gpa: std.mem.Allocator, process: HANDLE, dll: []const u8, entry: []const u8, arg: ?[]const u8) !void {
    // Find the export in the file first, so a broken dll never gets loaded.
    const bytes = Dir.cwd().readFileAlloc(io, dll, gpa, .limited(64 << 20)) catch |err| {
        log("could not read {s}: {t}", .{ dll, err });
        return error.NoCore;
    };
    var img = pe.Image.parse(gpa, bytes, false) catch return error.BadCore;
    const init_rva = img.exportRva(entry) orelse return error.NoInitExport;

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

    var remote_arg: ?*anyopaque = null;
    if (arg) |bytes_| {
        // Not freed: the thread may outlive our wait for it.
        remote_arg = VirtualAllocEx(process, null, bytes_.len, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE) orelse return error.AllocFailed;
        if (WriteProcessMemory(process, remote_arg.?, bytes_.ptr, bytes_.len, null) == .FALSE) return error.WriteFailed;
    }
    const init_fn: *const anyopaque = @ptrFromInt(@intFromPtr(base) + init_rva);
    const code = try runRemote(process, init_fn, remote_arg);
    if (code != 0) {
        log("{s} returned {d}", .{ entry, code });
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

test "newer" {
    try std.testing.expect(newer("2.0.101400", "2.0.101321"));
    try std.testing.expect(!newer("2.0.9", "2.0.10"));
    try std.testing.expect(newer("2.0.1.1", "2.0.1"));
}
