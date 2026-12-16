//! Updates from inside Discord: look for a new version by ourselves, or when asked on the
//! Helicord page, and install it.
//!
//! None of the work happens in Discord's process: `helicord-install`, next to our library, does
//! the download and replaces the files, and leaves what came of it in update.json. Discord keeps
//! using the old files until it's restarted.

const std = @import("std");
const os = @import("os");
const config = @import("config.zig");
const files = @import("files.zig");
const log = @import("log.zig");
const ui_thread = @import("ui_thread.zig");
const thread = @import("thread.zig");
const panel = @import("ui/panel.zig");
const input = @import("ui/input.zig");

const Ui = thread.Ui;

/// What happens without being asked. The names are what settings.json has; the launcher reads it too.
pub const Mode = enum { auto, notify, off };

pub const State = enum {
    /// Nobody has looked yet.
    unknown,
    checking,
    current,
    available,
    installing,
    /// Installed, and waiting for Discord to restart.
    installed,
    failed,
};

pub var state: State = .unknown;
/// Show the notice over the window (ui/notice.zig).
pub var notice = false;

var version_buf: [40]u8 = undefined;
var version_len: usize = 0;
var message_buf: [300]u8 = undefined;
var message_len: usize = 0;
var helper: ?os.Helper = null;
/// The run in progress is one nobody asked for.
var by_itself = false;
var started = false;

const report_name = "update.json"; // install/setup.zig
const installer = "helicord-install" ++ os.program_suffix;
const first_check_ms = 20_000;
const check_again_ms = 6 * 60 * 60 * 1000;
const poll_ms = 500;

/// The version `available`, `installing` and `installed` are about.
pub fn version() []const u8 {
    return version_buf[0..version_len];
}

/// What went wrong.
pub fn message() []const u8 {
    return message_buf[0..message_len];
}

pub fn busy() bool {
    return state == .checking or state == .installing;
}

pub fn mode(on_ui: Ui) Mode {
    return std.meta.stringToEnum(Mode, config.getOwn(on_ui, "updates") orelse "") orelse .notify;
}

pub fn setMode(on_ui: Ui, m: Mode) void {
    config.setOwn(on_ui, "updates", @tagName(m));
    log.info("updates: {t}", .{m});
}

/// Once there's a window, and with it timers. Cheap after the first call.
pub fn begin(on_ui: Ui) void {
    if (started) return;
    started = ui_thread.after(on_ui, first_check_ms, 0, null, &scheduled);
}

fn scheduled(on_ui: Ui, _: usize, _: ?*anyopaque) void {
    _ = ui_thread.after(on_ui, check_again_ms, 0, null, &scheduled);
    // In a dev run an update would replace the build being worked on.
    if (log.dev() or busy() or state == .installed) return;
    switch (mode(on_ui)) {
        .off => {},
        .notify => run(on_ui, .checking, true),
        .auto => run(on_ui, .installing, true),
    }
}

pub fn check(on_ui: Ui) void {
    if (!busy()) run(on_ui, .checking, false);
}

pub fn install(on_ui: Ui) void {
    if (!busy()) run(on_ui, .installing, false);
}

fn run(on_ui: Ui, what: State, unasked: bool) void {
    by_itself = unasked;
    files.remove(report_name);
    var buf: os.PathBuffer = undefined;
    const exe = os.beside(&buf, installer) orelse return;
    helper = if (!files.exists(installer))
        null
    else if (what == .checking)
        os.Helper.start(exe, &.{ "check", "--report" })
    else
        os.Helper.start(exe, &.{ "update", "--report" });
    if (helper == null) {
        fail(installer ++ " could not be started.");
    } else if (!ui_thread.after(on_ui, poll_ms, 0, null, &poll)) {
        fail("No timer free.");
    } else state = what;
    changed(on_ui);
}

fn poll(on_ui: Ui, _: usize, _: ?*anyopaque) void {
    const h = helper orelse return;
    if (h.running()) {
        // Can't fail right after this one freed its place.
        _ = ui_thread.after(on_ui, poll_ms, 0, null, &poll);
        return;
    }
    h.close();
    helper = null;
    const gpa = std.heap.smp_allocator;
    const text = files.read(gpa, report_name, 64 << 10);
    defer if (text) |t| gpa.free(t);
    files.remove(report_name);
    read(gpa, text orelse "");
    if (state == .failed) log.info("updates: {s}", .{message()}) else log.info("updates: {t} {s}", .{ state, version() });
    if (by_itself) notice = state == .available or state == .installed;
    changed(on_ui);
}

/// install/main.zig writes it.
const Report = struct { state: State, version: []const u8 = "", message: []const u8 = "" };

fn read(gpa: std.mem.Allocator, text: []const u8) void {
    const r = std.json.parseFromSlice(Report, gpa, text, .{ .ignore_unknown_fields = true }) catch
        return fail(installer ++ " ended without saying how it went.");
    defer r.deinit();
    switch (r.value.state) {
        .current, .available, .installed => state = r.value.state,
        else => return fail(r.value.message),
    }
    version_len = @min(r.value.version.len, version_buf.len);
    @memcpy(version_buf[0..version_len], r.value.version[0..version_len]);
}

fn fail(why: []const u8) void {
    state = .failed;
    message_len = @min(why.len, message_buf.len);
    // Not in the middle of a character.
    while (message_len < why.len and message_len > 0 and why[message_len] & 0xc0 == 0x80) message_len -= 1;
    @memcpy(message_buf[0..message_len], why[0..message_len]);
}

fn changed(on_ui: Ui) void {
    panel.refresh(on_ui);
    input.redraw(on_ui);
}

test "reports" {
    const gpa = std.testing.allocator;
    defer state = .unknown;
    read(gpa, "{\"state\":\"available\",\"version\":\"0.0.3\",\"message\":\"Helicord 0.0.3 is available.\"}");
    try std.testing.expectEqual(.available, state);
    try std.testing.expectEqualStrings("0.0.3", version());
    read(gpa, "{\"state\":\"failed\",\"message\":\"no network\"}");
    try std.testing.expectEqual(.failed, state);
    try std.testing.expectEqualStrings("no network", message());
    for ([_][]const u8{ "", "{", "{\"state\":\"checking\"}" }) |bad| {
        state = .current;
        read(gpa, bad);
        try std.testing.expectEqual(.failed, state);
    }
}
