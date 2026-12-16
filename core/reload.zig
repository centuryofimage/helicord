//! Swapping the running core for a new build without restarting Discord, in
//! dev runs only (tools/live/reload.sh). Every restart is another login to
//! Discord's gateway, and they add up while working on a plugin.
//!
//! The script copies the new woycord.dll to `woycord-reload-<n>.dll` beside
//! this one and writes that name to `reload.txt`. Between two frames, on the
//! UI thread, this core loads it, takes out its own hooks and patches, and
//! calls the new one's `woycord_reload` with what can't be had a second time.
//!
//! The old DLL is never unloaded: GPUI can still hold elements of ours from
//! the last frame, and a worker thread may be on its way out of a hook.

const std = @import("std");
const files = @import("files.zig");
const log = @import("log.zig");
const hook = @import("hook.zig");
const events = @import("events.zig");
const ui_thread = @import("ui_thread.zig");
const thread = @import("thread.zig");
const user_settings = @import("user_settings.zig");
const settings_page = @import("ui/settings_page.zig");
const input = @import("ui/input.zig");

const WCHAR = u16;
extern "kernel32" fn LoadLibraryW(path: [*:0]const WCHAR) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn FreeLibrary(module: *anyopaque) callconv(.winapi) std.os.windows.BOOL;

const request_file = "reload.txt";
const gpa = std.heap.smp_allocator;

/// What the old core hands the new one. Both are different builds, so this is
/// a fixed layout: change `version_now` with it.
pub const Handover = extern struct {
    version: u32 = version_now,
    /// Discord's Arc<Client>, with the strong reference the old core held.
    client: usize,
    /// The window to redraw.
    window: usize,
    /// Events since login, oldest first. Only valid during the call.
    events: ?[*]const Past,
    event_count: usize,
};
pub const Past = extern struct {
    sequence: u64,
    name: [*]const u8,
    name_len: usize,
    json: [*]const u8,
    json_len: usize,
};
pub const version_now = 1;

const ReloadFn = *const fn (*const Handover) callconv(.winapi) u32;

/// From a timer. True if this core was replaced, and must do nothing more.
pub fn check(on_ui: thread.Ui) bool {
    const text = files.read(gpa, request_file, 100) orelse return false;
    defer gpa.free(text);
    files.remove(request_file);
    const name = std.mem.trim(u8, text, " \r\n");
    // Only our own copies, from our own folder.
    if (!std.mem.startsWith(u8, name, "woycord-reload-") or !std.mem.endsWith(u8, name, ".dll") or std.mem.indexOfAny(u8, name, "/\\:") != null) {
        log.info("reload: {s} doesn't name a copy of the core", .{request_file});
        return false;
    }
    var path: [600]WCHAR = undefined;
    const dll = LoadLibraryW(files.beside(&path, name) orelse return false) orelse {
        log.info("reload: could not load {s}", .{name});
        return false;
    };
    const next: ReloadFn = @ptrCast(@alignCast(GetProcAddress(dll, "woycord_reload") orelse {
        log.info("reload: {s} has no woycord_reload", .{name});
        _ = FreeLibrary(dll);
        return false;
    }));

    log.info("reload: handing over to {s}", .{name});
    hook.detachAll();
    settings_page.undo();
    ui_thread.stop(on_ui);
    const past = events.past(on_ui, gpa) catch &.{};
    defer gpa.free(past);
    const rc = next(&.{
        .client = user_settings.release(on_ui),
        .window = input.knownWindow(),
        .events = past.ptr,
        .event_count = past.len,
    });
    if (rc != 0) log.info("reload: the new core failed ({d}); woycord is off until Discord restarts", .{rc});
    events.forgetPast(on_ui);
    return true;
}
