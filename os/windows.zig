//! os.zig for Windows.

const std = @import("std");
const os = @import("os.zig");

const L = std.unicode.utf8ToUtf16LeStringLiteral;
const Str = ?[*:0]const u16;
const HWND = ?*anyopaque;

extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "user32" fn MessageBoxW(parent: HWND, text: Str, title: Str, flags: u32) callconv(.winapi) c_int;
extern "user32" fn SetWindowPos(window: HWND, after: isize, x: c_int, y: c_int, w: c_int, h: c_int, flags: u32) callconv(.winapi) std.os.windows.BOOL;

/// commctrl.h declares these two with 1-byte packing.
const Button = extern struct { id: c_int align(1), text: Str align(1) };
const TaskDialogConfig = extern struct {
    size: u32 align(1) = @sizeOf(TaskDialogConfig),
    parent: HWND align(1) = null,
    instance: ?*anyopaque align(1) = null,
    flags: u32 align(1) = 0,
    common_buttons: u32 align(1) = 0,
    title: Str align(1) = null,
    icon: usize align(1) = 0,
    heading: Str align(1) = null,
    text: Str align(1) = null,
    button_count: u32 align(1) = 0,
    buttons: ?[*]const Button align(1) = null,
    default_button: c_int align(1) = 0,
    radio_count: u32 align(1) = 0,
    radios: ?[*]const Button align(1) = null,
    default_radio: c_int align(1) = 0,
    checkbox: Str align(1) = null,
    details: Str align(1) = null,
    details_open: Str align(1) = null,
    details_closed: Str align(1) = null,
    footer_icon: usize align(1) = 0,
    footer: Str align(1) = null,
    callback: ?*const fn (HWND, u32, usize, isize, isize) callconv(.winapi) i32 align(1) = null,
    callback_data: isize align(1) = 0,
    width: u32 align(1) = 0,
};
const TaskDialogIndirect = *const fn (config: *const TaskDialogConfig, button: *c_int, radio: ?*c_int, checked: ?*c_int) callconv(.winapi) i32;

const LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x800;
const TDF_ALLOW_DIALOG_CANCELLATION = 0x8;
const TDCBF_OK_BUTTON = 0x1;
const TD_INFORMATION_ICON = 0xfffd;
const TDN_CREATED = 0;
const MB_ICONINFORMATION = 0x40;
const MB_TOPMOST = 0x40000;
const IDOK = 1;
const other_id = 100;

pub fn ask(_: std.Io, gpa: std.mem.Allocator, m: os.Message) !os.Answer {
    const title = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.title);
    defer gpa.free(title);
    const heading = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.heading);
    defer gpa.free(heading);
    const text = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.text);
    defer gpa.free(text);
    const other = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.other);
    defer gpa.free(other);

    if (taskDialog()) |dialog| {
        const buttons = [_]Button{.{ .id = other_id, .text = other }};
        var pressed: c_int = 0;
        if (dialog(&.{
            .flags = TDF_ALLOW_DIALOG_CANCELLATION,
            .common_buttons = TDCBF_OK_BUTTON,
            .title = title,
            .icon = TD_INFORMATION_ICON,
            .heading = heading,
            .text = text,
            .button_count = buttons.len,
            .buttons = &buttons,
            .default_button = IDOK,
            .callback = &toFront,
        }, &pressed, null, null) >= 0) return if (pressed == other_id) .other else .ok;
    }
    const both = try std.mem.concatWithSentinel(gpa, u16, &.{ heading, L("\n\n"), text }, 0);
    defer gpa.free(both);
    return if (MessageBoxW(null, both, title, MB_ICONINFORMATION | MB_TOPMOST) == 0) error.NoMessageBox else .ok;
}

/// Only in version 6 of comctl32, which a program gets by asking for it in its
/// manifest (os/windows.manifest). Looked up here and not linked, because an
/// exe that links it doesn't start at all without the manifest.
fn taskDialog() ?TaskDialogIndirect {
    const lib = LoadLibraryExW(L("comctl32.dll"), null, LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return null;
    return @ptrCast(GetProcAddress(lib, "TaskDialogIndirect") orelse return null);
}

/// Above the window of whatever we just started.
fn toFront(window: HWND, event: u32, _: usize, _: isize, _: isize) callconv(.winapi) i32 {
    const topmost = -1;
    const keep_place_and_size = 0x1 | 0x2;
    if (event == TDN_CREATED) _ = SetWindowPos(window, topmost, 0, 0, 0, 0, keep_place_and_size);
    return 0;
}

// ---- For the core ----------------------------------------------------------

const BOOL = std.os.windows.BOOL;
const HANDLE = *anyopaque;
const INVALID: HANDLE = @ptrFromInt(std.math.maxInt(usize));

extern "kernel32" fn GetModuleHandleExW(flags: u32, address: ?*const anyopaque, module: *?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleHandleW(name: Str) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]u16, size: u32) callconv(.winapi) u32;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, sa: ?*anyopaque, disposition: u32, flags: u32, template: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn ReadFile(file: HANDLE, buf: [*]u8, len: u32, read: *u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(file: HANDLE, buf: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetFileSizeEx(file: HANDLE, size: *i64) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFileW(name: [*:0]const u16) callconv(.winapi) BOOL;
extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: [*:0]const u16, flags: u32) callconv(.winapi) BOOL;
extern "kernel32" fn CreateDirectoryW(path: [*:0]const u16, sa: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn FindFirstFileW(pattern: [*:0]const u16, data: *FindData) callconv(.winapi) HANDLE;
extern "kernel32" fn FindNextFileW(handle: HANDLE, data: *FindData) callconv(.winapi) BOOL;
extern "kernel32" fn FindClose(handle: HANDLE) callconv(.winapi) BOOL;

/// A path or other text of ours as Windows wants it.
const Wide = struct {
    buf: [1024]u16,

    fn of(w: *Wide, s: []const u8) ?[*:0]const u16 {
        // Never more units than bytes.
        if (s.len >= w.buf.len) return null;
        const n = std.unicode.wtf8ToWtf16Le(&w.buf, s) catch return null;
        w.buf[n] = 0;
        return w.buf[0..n :0];
    }
};

/// The module this code is in, not the exe.
fn self() ?*anyopaque {
    const from_address = 0x4;
    const unchanged_refcount = 0x2;
    var me: ?*anyopaque = null;
    return if (GetModuleHandleExW(from_address | unchanged_refcount, @ptrCast(&self), &me) == .FALSE) null else me;
}

pub fn libraryPath(buf: *os.PathBuffer) ?[]const u8 {
    var wide: [1024]u16 = undefined;
    const n = GetModuleFileNameW(self() orelse return null, &wide, wide.len);
    if (n == 0 or n >= wide.len or std.unicode.calcWtf8Len(wide[0..n]) > buf.len) return null;
    return buf[0..std.unicode.wtf16LeToWtf8(buf, wide[0..n])];
}

const GENERIC_READ = 0x8000_0000;
const GENERIC_WRITE = 0x4000_0000;
const FILE_APPEND_DATA = 0x4;
const SYNCHRONIZE = 0x100000;
const FILE_SHARE_READ = 1;
const FILE_SHARE_WRITE = 2;
const CREATE_ALWAYS = 2;
const OPEN_EXISTING = 3;
const OPEN_ALWAYS = 4;

fn openFile(path: []const u8, access: u32, share: u32, disposition: u32) ?HANDLE {
    var w: Wide = undefined;
    const f = CreateFileW(w.of(path) orelse return null, access, share, null, disposition, 0, null);
    return if (f == INVALID) null else f;
}

pub fn exists(path: [:0]const u8) bool {
    const f = openFile(path, GENERIC_READ, FILE_SHARE_READ, OPEN_EXISTING) orelse return false;
    _ = CloseHandle(f);
    return true;
}

pub fn readFile(gpa: std.mem.Allocator, path: [:0]const u8, max: usize) ?[]u8 {
    const f = openFile(path, GENERIC_READ, FILE_SHARE_READ, OPEN_EXISTING) orelse return null;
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

pub fn writeFile(path: [:0]const u8, data: []const u8) bool {
    const f = openFile(path, GENERIC_WRITE, 0, CREATE_ALWAYS) orelse return false;
    defer _ = CloseHandle(f);
    var written: u32 = 0;
    return WriteFile(f, data.ptr, @intCast(data.len), &written, null) != .FALSE and written == data.len;
}

pub fn removeFile(path: [:0]const u8) void {
    var w: Wide = undefined;
    _ = DeleteFileW(w.of(path) orelse return);
}

pub fn renameFile(from: [:0]const u8, to: [:0]const u8) bool {
    const replace_existing = 1;
    const write_through = 8;
    var a: Wide = undefined;
    var b: Wide = undefined;
    return MoveFileExW(a.of(from) orelse return false, b.of(to) orelse return false, replace_existing | write_through) != .FALSE;
}

pub fn makeFolder(path: [:0]const u8) void {
    var w: Wide = undefined;
    _ = CreateDirectoryW(w.of(path) orelse return, null);
}

const FindData = extern struct {
    attributes: u32,
    times: [6]u32,
    size_high: u32,
    size_low: u32,
    reserved: [2]u32,
    name: [260]u16,
    alt_name: [14]u16,
    // Older SDKs stop here; newer ones add three fields we don't read.
    extra: [3]u32,
};

pub fn eachFile(folder: [:0]const u8, suffix: []const u8, context: anytype, f: fn (@TypeOf(context), []const u8) void) void {
    const FILE_ATTRIBUTE_DIRECTORY = 0x10;
    var buf: os.PathBuffer = undefined;
    const pattern = std.fmt.bufPrint(&buf, "{s}\\*", .{folder}) catch return;
    var w: Wide = undefined;
    var data: FindData = undefined;
    const find = FindFirstFileW(w.of(pattern) orelse return, &data);
    if (find == INVALID) return;
    defer _ = FindClose(find);
    while (true) {
        var name_buf: [260 * 3]u8 = undefined;
        const name = name_buf[0..std.unicode.wtf16LeToWtf8(&name_buf, std.mem.sliceTo(&data.name, 0))];
        if (data.attributes & FILE_ATTRIBUTE_DIRECTORY == 0 and std.ascii.endsWithIgnoreCase(name, suffix)) f(context, name);
        if (FindNextFileW(find, &data) == .FALSE) return;
    }
}

pub const newline = "\r\n";

pub const Output = struct {
    handle: HANDLE,

    extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?HANDLE;

    /// Starts over if the file is longer than `max`.
    pub fn append(path: [:0]const u8, max: usize) ?Output {
        // FILE_APPEND_DATA alone, so every write goes to the end. GENERIC_WRITE
        // would include FILE_WRITE_DATA, and writes would start at offset 0.
        const access = FILE_APPEND_DATA | SYNCHRONIZE;
        const share = FILE_SHARE_READ | FILE_SHARE_WRITE;
        const f = openFile(path, access, share, OPEN_ALWAYS) orelse return null;
        var size: i64 = 0;
        if (GetFileSizeEx(f, &size) == .FALSE or size <= max) return .{ .handle = f };
        _ = CloseHandle(f);
        return .{ .handle = openFile(path, access, share, CREATE_ALWAYS) orelse return null };
    }

    pub fn stderr() ?Output {
        const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));
        const h = GetStdHandle(STD_ERROR_HANDLE) orelse return null;
        return if (h == INVALID) null else .{ .handle = h };
    }

    pub fn write(o: Output, data: []const u8) void {
        var written: u32 = 0;
        _ = WriteFile(o.handle, data.ptr, @intCast(data.len), &written, null);
    }

    pub fn close(o: Output) void {
        _ = CloseHandle(o.handle);
    }
};

const SystemTime = extern struct { year: u16, month: u16, weekday: u16, day: u16, hour: u16, minute: u16, second: u16, ms: u16 };
extern "kernel32" fn GetLocalTime(t: *SystemTime) callconv(.winapi) void;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn QueryPerformanceCounter(count: *i64) callconv(.winapi) BOOL;
extern "kernel32" fn QueryPerformanceFrequency(freq: *i64) callconv(.winapi) BOOL;

pub fn localTime() os.Time {
    var t: SystemTime = undefined;
    GetLocalTime(&t);
    return .{ .hour = t.hour, .minute = t.minute, .second = t.second, .ms = t.ms };
}

extern "kernel32" fn GetSystemTimeAsFileTime(t: *i64) callconv(.winapi) void;
extern "kernel32" fn FileTimeToSystemTime(t: *const i64, out: *SystemTime) callconv(.winapi) BOOL;
extern "kernel32" fn SystemTimeToFileTime(t: *const SystemTime, out: *i64) callconv(.winapi) BOOL;
extern "kernel32" fn SystemTimeToTzSpecificLocalTime(zone: ?*const anyopaque, utc: *const SystemTime, local: *SystemTime) callconv(.winapi) BOOL;

/// A FILETIME counts 100 ns from 1601.
const ticks = 10_000_000;
const from_1601 = 11_644_473_600;

pub fn unixTime() i64 {
    var t: i64 align(8) = 0;
    GetSystemTimeAsFileTime(&t);
    return @divFloor(t, ticks) - from_1601;
}

pub fn localOffset(unix: i64) i64 {
    const utc: i64 = (unix + from_1601) * ticks;
    var s: SystemTime = undefined;
    var l: SystemTime = undefined;
    var local: i64 = 0;
    if (!FileTimeToSystemTime(&utc, &s).toBool() or !SystemTimeToTzSpecificLocalTime(null, &s, &l).toBool() or
        !SystemTimeToFileTime(&l, &local).toBool()) return 0;
    return @divFloor(local - utc, ticks);
}

extern "kernel32" fn GetProcessHeap() callconv(.winapi) *anyopaque;
extern "kernel32" fn HeapAlloc(heap: *anyopaque, flags: u32, len: usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn HeapFree(heap: *anyopaque, flags: u32, p: *anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn HeapSize(heap: *anyopaque, flags: u32, p: *const anyopaque) callconv(.winapi) usize;
extern "kernel32" fn HeapValidate(heap: *anyopaque, flags: u32, p: *const anyopaque) callconv(.winapi) BOOL;

/// Rust's `System` takes blocks like ours, aligned to 16 at most, straight from
/// the process heap.
pub const rust_heap = struct {
    pub fn alloc(len: usize) ?usize {
        return @intFromPtr(HeapAlloc(GetProcessHeap(), 0, len) orelse return null);
    }

    pub fn free(p: usize) void {
        _ = HeapFree(GetProcessHeap(), 0, @ptrFromInt(p));
    }

    pub fn owns(p: usize, len: usize) bool {
        if (p == 0 or p % 16 != 0) return false;
        const block: *const anyopaque = @ptrFromInt(p);
        if (!HeapValidate(GetProcessHeap(), 0, block).toBool()) return false;
        const size = HeapSize(GetProcessHeap(), 0, block);
        return size != std.math.maxInt(usize) and size >= len;
    }
};

pub fn now() u64 {
    return GetTickCount64();
}

pub fn nowMicros() u64 {
    var count: i64 = 0;
    var per_second: i64 = 0;
    _ = QueryPerformanceCounter(&count);
    _ = QueryPerformanceFrequency(&per_second);
    return @intCast(@divTrunc(@as(i128, count) * 1_000_000, @max(per_second, 1)));
}

extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: ?[*]u16, size: u32) callconv(.winapi) u32;
extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const u16, value: Str) callconv(.winapi) BOOL;

pub fn hasEnv(name: [:0]const u8) bool {
    var w: Wide = undefined;
    return GetEnvironmentVariableW(w.of(name) orelse return false, null, 0) != 0;
}

pub fn setEnv(name: [:0]const u8, value: ?[:0]const u8) void {
    var n: Wide = undefined;
    var v: Wide = undefined;
    _ = SetEnvironmentVariableW(n.of(name) orelse return, if (value) |s| v.of(s) orelse return else null);
}

extern "kernel32" fn GetCurrentThread() callconv(.winapi) *anyopaque;
extern "kernel32" fn SetThreadDescription(thread: *anyopaque, name: [*:0]const u16) callconv(.winapi) i32;
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;

pub fn nameThread(name: [:0]const u8) void {
    var w: Wide = undefined;
    _ = SetThreadDescription(GetCurrentThread(), w.of(name) orelse return);
}

pub fn park() noreturn {
    while (true) Sleep(std.math.maxInt(u32));
}

test "thread name" {
    const k = struct {
        extern "kernel32" fn GetThreadDescription(thread: *anyopaque, name: *[*:0]u16) callconv(.winapi) i32;
        extern "kernel32" fn LocalFree(memory: *anyopaque) callconv(.winapi) ?*anyopaque;
        fn run(same: *bool) void {
            nameThread("helicord-discord-devs-pls-ignore");
            var name: [*:0]u16 = undefined;
            if (GetThreadDescription(GetCurrentThread(), &name) < 0) return;
            defer _ = LocalFree(name);
            same.* = std.mem.eql(u16, std.mem.span(name), L("helicord-discord-devs-pls-ignore"));
        }
    };
    var same = false;
    (try std.Thread.spawn(.{}, k.run, .{&same})).join();
    try std.testing.expect(same);
}

pub const library_suffix = ".dll";
pub const program_suffix = ".exe";

pub const Library = struct {
    module: *anyopaque,

    extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: *anyopaque) callconv(.winapi) BOOL;

    pub fn open(path: [:0]const u8) ?Library {
        var w: Wide = undefined;
        return .{ .module = LoadLibraryW(w.of(path) orelse return null) orelse return null };
    }

    pub fn symbol(l: Library, name: [:0]const u8) ?*const anyopaque {
        return GetProcAddress(l.module, name);
    }

    pub fn close(l: Library) void {
        _ = FreeLibrary(l.module);
    }
};

const MemoryBasicInformation = extern struct {
    base: usize,
    allocation_base: usize,
    allocation_protect: u32,
    partition_id: u16,
    region_size: usize,
    state: u32,
    protect: u32,
    kind: u32,
};
extern "kernel32" fn VirtualQuery(address: ?*const anyopaque, info: *MemoryBasicInformation, len: usize) callconv(.winapi) usize;
extern "kernel32" fn VirtualProtect(addr: *anyopaque, size: usize, new: u32, old: *u32) callconv(.winapi) BOOL;

const MEM_COMMIT = 0x1000;
const PAGE_NOACCESS = 0x01;
const PAGE_READWRITE = 0x04;
const PAGE_GUARD = 0x100;

/// The one region that holds all of [p, p+len).
fn query(p: usize, len: usize) ?MemoryBasicInformation {
    var info: MemoryBasicInformation = undefined;
    if (VirtualQuery(@ptrFromInt(p), &info, @sizeOf(MemoryBasicInformation)) == 0) return null;
    return if (info.state == MEM_COMMIT and p + len <= info.base + info.region_size) info else null;
}

pub fn readableRegion(p: usize, len: usize) ?os.Region {
    const info = query(p, len) orelse return null;
    if (info.protect & (PAGE_NOACCESS | PAGE_GUARD) != 0 or info.protect == 0) return null;
    return .{ .start = info.base, .end = info.base + info.region_size };
}

pub fn writable(p: usize, len: usize) bool {
    const info = query(p, len) orelse return false;
    return info.protect == PAGE_READWRITE;
}

pub fn writeConstant(p: usize, bytes: []const u8) bool {
    var protect: u32 = 0;
    const at: [*]u8 = @ptrFromInt(p);
    if (VirtualProtect(at, bytes.len, PAGE_READWRITE, &protect) == .FALSE) return false;
    // Volatile, or the compiler may drop a write to what it knows is constant.
    @memcpy(@as([*]volatile u8, at), bytes);
    _ = VirtualProtect(at, bytes.len, protect, &protect);
    return true;
}

pub fn exeBase() usize {
    return @intFromPtr(GetModuleHandleW(null));
}

extern "shell32" fn ShellExecuteW(hwnd: HWND, op: Str, file: [*:0]const u16, params: Str, dir: Str, show: c_int) callconv(.winapi) usize;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn CreateProcessW(app: Str, cmdline: ?[*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inherit: BOOL, flags: u32, env: ?*anyopaque, cwd: Str, si: *std.os.windows.STARTUPINFOW, pi: *[4]usize) callconv(.winapi) BOOL;
extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;

pub fn show(path: [:0]const u8) bool {
    const SW_SHOWNORMAL = 1;
    var w: Wide = undefined;
    // Above 32 is success.
    return ShellExecuteW(null, L("open"), w.of(path) orelse return false, null, null, SW_SHOWNORMAL) > 32;
}

extern "advapi32" fn RegGetValueW(key: usize, subkey: Str, value: Str, flags: u32, kind: ?*u32, data: ?*anyopaque, len: ?*u32) callconv(.winapi) i32;

pub fn openUrl(url: [:0]const u8) bool {
    const HKEY_CLASSES_ROOT: usize = @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000000)))));
    const RRF_RT_ANY = 0xffff;
    var scheme: [64:0]u8 = undefined;
    const len = std.mem.indexOfScalar(u8, url, ':') orelse return false;
    if (len == 0 or len >= scheme.len) return false;
    @memcpy(scheme[0..len], url[0..len]);
    scheme[len] = 0;
    var w: Wide = undefined;
    // Every registered scheme has this value, empty.
    if (RegGetValueW(HKEY_CLASSES_ROOT, w.of(scheme[0..len :0]) orelse return false, L("URL Protocol"), RRF_RT_ANY, null, null, null) != 0) return false;
    return show(url);
}

const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) i32;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "ole32" fn CoCreateInstance(class: *const Guid, outer: ?*anyopaque, context: u32, interface: *const Guid, out: *?*anyopaque) callconv(.winapi) i32;

/// SAPI 5.
pub const Speaker = struct {
    voice: *Voice,

    /// ISpVoice, with the methods we call at their places (sapi.h).
    const Voice = extern struct {
        methods: *const extern struct {
            _0: [2]usize,
            release: *const fn (*Voice) callconv(.winapi) u32,
            _3: [17]usize,
            speak: *const fn (*Voice, text: [*:0]const u16, flags: u32, stream: ?*u32) callconv(.winapi) i32,
            _21: [7]usize,
            set_rate: *const fn (*Voice, i32) callconv(.winapi) i32,
            _29: usize,
            set_volume: *const fn (*Voice, u16) callconv(.winapi) i32,
        },
    };
    const class: Guid = .{ .a = 0x96749377, .b = 0x3391, .c = 0x11d2, .d = .{ 0x9e, 0xe3, 0x00, 0xc0, 0x4f, 0x79, 0x73, 0x96 } };
    const interface: Guid = .{ .a = 0x6c44df74, .b = 0x72b9, .c = 0x4992, .d = .{ 0xa1, 0xec, 0xef, 0x99, 0x6e, 0x04, 0x22, 0xd4 } };

    pub fn open() ?Speaker {
        const COINIT_MULTITHREADED = 0;
        const CLSCTX_INPROC_SERVER = 1;
        if (CoInitializeEx(null, COINIT_MULTITHREADED) < 0) return null;
        var out: ?*anyopaque = null;
        if (CoCreateInstance(&class, null, CLSCTX_INPROC_SERVER, &interface, &out) >= 0) if (out) |voice|
            return .{ .voice = @ptrCast(@alignCast(voice)) };
        CoUninitialize();
        return null;
    }

    /// Returns once it's been said.
    pub fn say(s: Speaker, speech: os.Speech) bool {
        const SPF_IS_XML = 8;
        var utf8: [4096]u8 = undefined;
        var wide: [4096:0]u16 = undefined;
        const text = markup(&utf8, speech) orelse return false;
        const len = std.unicode.utf8ToUtf16Le(&wide, text) catch return false;
        wide[len] = 0;
        _ = s.voice.methods.set_rate(s.voice, @trunc(speech.speed() * 10));
        _ = s.voice.methods.set_volume(s.voice, @trunc(std.math.clamp(speech.volume, 0, 1) * 100));
        return s.voice.methods.speak(s.voice, &wide, SPF_IS_XML, null) >= 0;
    }

    /// SAPI's XML picks a voice by name, and its default if there's none.
    fn markup(buf: []u8, speech: os.Speech) ?[]const u8 {
        var w: std.Io.Writer = .fixed(buf);
        write(&w, speech) catch return null;
        return w.buffered();
    }

    fn write(w: *std.Io.Writer, speech: os.Speech) !void {
        if (speech.voice.len == 0) return escape(w, speech.text);
        try w.writeAll("<voice optional=\"Name=");
        try escape(w, speech.voice);
        try w.writeAll("\">");
        try escape(w, speech.text);
        try w.writeAll("</voice>");
    }

    fn escape(w: *std.Io.Writer, s: []const u8) !void {
        for (s) |c| switch (c) {
            '<' => try w.writeAll("&lt;"),
            '>' => try w.writeAll("&gt;"),
            '&' => try w.writeAll("&amp;"),
            '"' => try w.writeAll("&quot;"),
            else => try w.writeByte(c),
        };
    }

    pub fn close(s: Speaker) void {
        _ = s.voice.methods.release(s.voice);
        CoUninitialize();
    }
};

test "speech markup" {
    var buf: [200]u8 = undefined;
    try std.testing.expectEqualStrings("a &lt;b&gt; &amp; c", Speaker.markup(&buf, .{ .text = "a <b> & c" }).?);
    try std.testing.expectEqualStrings("<voice optional=\"Name=Zira\">hi</voice>", Speaker.markup(&buf, .{ .text = "hi", .voice = "Zira" }).?);
    try std.testing.expectEqual(null, Speaker.markup(buf[0..3], .{ .text = "hello" }));
}

pub fn processId() u32 {
    return GetCurrentProcessId();
}

pub fn start(path: [:0]const u8) bool {
    var w: Wide = undefined;
    var si = std.mem.zeroes(std.os.windows.STARTUPINFOW);
    si.cb = @sizeOf(std.os.windows.STARTUPINFOW);
    var pi: [4]usize = undefined;
    if (CreateProcessW(w.of(path) orelse return false, null, null, null, .FALSE, 0, null, null, &si, &pi) == .FALSE) return false;
    _ = CloseHandle(@ptrFromInt(pi[0]));
    _ = CloseHandle(@ptrFromInt(pi[1]));
    return true;
}

pub const Helper = struct {
    process: *anyopaque,

    extern "kernel32" fn WaitForSingleObject(h: *anyopaque, ms: u32) callconv(.winapi) u32;

    pub fn start(path: [:0]const u8, comptime args: []const [:0]const u8) ?Helper {
        const CREATE_NO_WINDOW = 0x08000000;
        // The first word is only a name: the program is in `app`.
        comptime var line: [:0]const u8 = "helper";
        inline for (args) |a| line = line ++ " " ++ a;
        // CreateProcessW writes to it.
        var command = L(line).*;
        var w: Wide = undefined;
        var si = std.mem.zeroes(std.os.windows.STARTUPINFOW);
        si.cb = @sizeOf(std.os.windows.STARTUPINFOW);
        var pi: [4]usize = undefined;
        if (CreateProcessW(w.of(path) orelse return null, &command, null, null, .FALSE, CREATE_NO_WINDOW, null, null, &si, &pi) == .FALSE) return null;
        _ = CloseHandle(@ptrFromInt(pi[1]));
        return .{ .process = @ptrFromInt(pi[0]) };
    }

    pub fn running(h: Helper) bool {
        const WAIT_TIMEOUT = 0x102;
        return WaitForSingleObject(h.process, 0) == WAIT_TIMEOUT;
    }

    pub fn close(h: Helper) void {
        _ = CloseHandle(h.process);
    }
};

pub fn exit() noreturn {
    ExitProcess(0);
}

/// A message-only window: GPUI's message loop (GetMessage for every window of
/// the thread, then DispatchMessage) calls its window procedure.
pub const Loop = struct {
    window: usize,

    pub const needs_turns = false;

    const WndProc = *const fn (usize, u32, usize, isize) callconv(.winapi) isize;
    const WndClass = extern struct {
        style: u32 = 0,
        proc: WndProc,
        cls_extra: c_int = 0,
        wnd_extra: c_int = 0,
        instance: ?*anyopaque,
        icon: usize = 0,
        cursor: usize = 0,
        background: usize = 0,
        menu: Str = null,
        name: [*:0]const u16,
    };
    extern "user32" fn RegisterClassW(class: *const WndClass) callconv(.winapi) u16;
    extern "user32" fn CreateWindowExW(ex: u32, class: [*:0]const u16, name: Str, style: u32, x: c_int, y: c_int, w: c_int, h: c_int, parent: isize, menu: usize, instance: ?*anyopaque, param: usize) callconv(.winapi) usize;
    extern "user32" fn DefWindowProcW(usize, u32, usize, isize) callconv(.winapi) isize;
    extern "user32" fn PostMessageW(usize, u32, usize, isize) callconv(.winapi) BOOL;
    extern "user32" fn SetTimer(usize, id: usize, ms: u32, proc: usize) callconv(.winapi) usize;
    extern "user32" fn KillTimer(usize, id: usize) callconv(.winapi) BOOL;
    extern "user32" fn DestroyWindow(usize) callconv(.winapi) BOOL;

    const HWND_MESSAGE = -3;
    const WM_TIMER = 0x113;
    const WM_APP = 0x8000;

    /// `woken` runs after each `wake`, `rang` when a timer is up.
    pub fn open(comptime woken: fn () void, comptime rang: fn (id: usize) void) ?Loop {
        const Proc = struct {
            fn proc(h: usize, msg: u32, w: usize, l: isize) callconv(.winapi) isize {
                switch (msg) {
                    WM_APP => woken(),
                    WM_TIMER => {
                        _ = KillTimer(h, w);
                        rang(w);
                    },
                    else => return DefWindowProcW(h, msg, w, l),
                }
                return 0;
            }
        };
        // Our DLL, not the exe: a reloaded core registers the class again, and
        // with the same instance it would get the old one's procedure.
        const class: WndClass = .{ .proc = &Proc.proc, .instance = self(), .name = L("HelicordUiThread") };
        _ = RegisterClassW(&class);
        const h = CreateWindowExW(0, class.name, null, 0, 0, 0, 0, 0, HWND_MESSAGE, 0, class.instance, 0);
        return if (h == 0) null else .{ .window = h };
    }

    /// Also drops its timers.
    pub fn close(l: Loop) void {
        _ = DestroyWindow(l.window);
    }

    /// From any thread.
    pub fn wake(l: Loop) void {
        _ = PostMessageW(l.window, WM_APP, 0, 0);
    }

    /// Rings once. `id` isn't 0.
    pub fn timer(l: Loop, id: usize, ms: u32) bool {
        return SetTimer(l.window, id, ms, 0) != 0;
    }
};

test "TASKDIALOGCONFIG as commctrl.h lays it out" {
    try std.testing.expectEqual(160, @sizeOf(TaskDialogConfig));
    try std.testing.expectEqual(12, @sizeOf(Button));
}
