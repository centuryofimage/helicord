//! Running code on Discord's UI thread, between events rather than inside a
//! frame: plugin event callbacks and timers.
//!
//! Windows: a message-only window made on the UI thread. GPUI's message loop
//! (GetMessage for every window of the thread, then DispatchMessage) calls our
//! window procedure. Other platforms need their own `ensure`, `post` and
//! `startTimer` (a CFRunLoop source on macOS, the calloop channel on Linux).

const std = @import("std");
const log = @import("log.zig");
const thread = @import("thread.zig");

const WCHAR = u16;
const BOOL = std.os.windows.BOOL;
const L = std.unicode.utf8ToUtf16LeStringLiteral;
const HWND = usize;
const WndProc = *const fn (HWND, u32, usize, isize) callconv(.winapi) isize;
const WndClass = extern struct {
    style: u32 = 0,
    proc: WndProc,
    cls_extra: c_int = 0,
    wnd_extra: c_int = 0,
    instance: usize,
    icon: usize = 0,
    cursor: usize = 0,
    background: usize = 0,
    menu: ?[*:0]const WCHAR = null,
    name: [*:0]const WCHAR,
};
extern "user32" fn RegisterClassW(class: *const WndClass) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(ex: u32, class: [*:0]const WCHAR, name: ?[*:0]const WCHAR, style: u32, x: c_int, y: c_int, w: c_int, h: c_int, parent: isize, menu: usize, instance: usize, param: usize) callconv(.winapi) HWND;
extern "user32" fn DefWindowProcW(HWND, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn PostMessageW(HWND, u32, usize, isize) callconv(.winapi) BOOL;
extern "user32" fn SetTimer(HWND, id: usize, ms: u32, proc: usize) callconv(.winapi) usize;
extern "user32" fn KillTimer(HWND, id: usize) callconv(.winapi) BOOL;
extern "user32" fn DestroyWindow(HWND) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleHandleExW(flags: u32, address: ?*const anyopaque, module: *usize) callconv(.winapi) BOOL;

const HWND_MESSAGE = -3;
const WM_TIMER = 0x113;
const WM_APP = 0x8000;

var hwnd: std.atomic.Value(HWND) = .init(0);
var tried = false;
/// Called for each `post`, on the UI thread.
var on_post: ?*const fn (thread.Ui) void = null;

pub fn init(posted: *const fn (thread.Ui) void) void {
    on_post = posted;
}

/// Make the window, which belongs to the thread that makes it. Cheap after the
/// first call.
pub fn ensure(_: thread.Ui) void {
    if (tried) return;
    tried = true;
    // Our DLL, not the exe: a reloaded core registers the class again, and
    // with the same instance it would get the old one's procedure.
    var instance: usize = 0;
    _ = GetModuleHandleExW(0x4 | 0x2, @ptrCast(&ensure), &instance);
    const class: WndClass = .{ .proc = &proc, .instance = instance, .name = L("WoycordUiThread") };
    _ = RegisterClassW(&class);
    const h = CreateWindowExW(0, class.name, null, 0, 0, 0, 0, 0, HWND_MESSAGE, 0, instance, 0);
    if (h == 0) {
        log.info("ui thread: no message window; plugin events and timers are off", .{});
        return;
    }
    hwnd.store(h, .release);
    // Anything queued before the window existed.
    post();
}

extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

/// Milliseconds since the machine started.
pub fn now() u64 {
    return GetTickCount64();
}

/// Take the window and its timers down. Also from a timer.
pub fn stop(_: thread.Ui) void {
    const h = hwnd.swap(0, .acq_rel);
    if (h != 0) _ = DestroyWindow(h);
    tried = true;
}

/// Ask for `on_post` to run on the UI thread. Any thread.
pub fn post() void {
    const h = hwnd.load(.acquire);
    if (h != 0) _ = PostMessageW(h, WM_APP, 0, 0);
}

const TimerFn = *const fn (on_ui: thread.Ui, ctx: usize, user: ?*anyopaque) void;
const Timer = struct { run: ?TimerFn = null, ctx: usize = 0, user: ?*anyopaque = null };
var timers: [64]Timer = @splat(.{});

/// Run `f` once after `ms`. False when there's no room.
pub fn after(_: thread.Ui, ms: u32, ctx: usize, user: ?*anyopaque, f: TimerFn) bool {
    const h = hwnd.load(.acquire);
    if (h == 0) return false;
    for (&timers, 1..) |*t, id| {
        if (t.run != null) continue;
        if (SetTimer(h, id, ms, 0) == 0) return false;
        t.* = .{ .run = f, .ctx = ctx, .user = user };
        return true;
    }
    return false;
}

fn proc(h: HWND, msg: u32, w: usize, l: isize) callconv(.winapi) isize {
    switch (msg) {
        WM_APP => if (on_post) |f| f(thread.enter("ui_thread.post") orelse return 0),
        WM_TIMER => {
            _ = KillTimer(h, w);
            if (w == 0 or w > timers.len) return 0;
            const t = timers[w - 1];
            timers[w - 1] = .{};
            if (t.run) |f| f(thread.enter("ui_thread.after") orelse return 0, t.ctx, t.user);
        },
        else => return DefWindowProcW(h, msg, w, l),
    }
    return 0;
}
