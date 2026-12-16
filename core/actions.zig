//! What the Helicord page's buttons do.

const std = @import("std");
const os = @import("os");
const log = @import("log.zig");

pub fn openLog() void {
    show("helicord.log");
}

pub fn openPlugins() void {
    var buf: os.PathBuffer = undefined;
    os.makeFolder(os.beside(&buf, "plugins") orelse return);
    show("plugins");
}

fn show(name: []const u8) void {
    var buf: os.PathBuffer = undefined;
    if (!os.show(os.beside(&buf, name) orelse return)) log.info("actions: could not open {s}", .{name});
}

/// Start the launcher, which waits for this process to exit (HELICORD_WAIT_PID)
/// before starting Discord again, then exit.
pub fn restart() void {
    var buf: os.PathBuffer = undefined;
    const launcher = os.beside(&buf, "helicord-launcher" ++ os.program_suffix) orelse return;
    var pid: [16]u8 = undefined;
    os.setEnv("HELICORD_WAIT_PID", std.fmt.bufPrintSentinel(&pid, "{d}", .{os.processId()}, 0) catch return);
    if (!os.start(launcher)) {
        os.setEnv("HELICORD_WAIT_PID", null);
        log.info("actions: could not start the launcher, not restarting", .{});
        return;
    }
    log.info("actions: restarting Discord", .{});
    os.exit();
}
