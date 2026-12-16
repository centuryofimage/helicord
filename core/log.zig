//! helicord.log, next to our library. One line per call, written straight
//! through, so a crash right after a log call still leaves the line on disk.

const std = @import("std");
const os = @import("os");

var file: ?os.Output = null;
/// With HELICORD_DEV set, lines also go to stderr, which `helicord-launcher`
/// in dev mode shares with its terminal.
var mirror: ?os.Output = null;
var lock: std.atomic.Value(bool) = .init(false);

/// Open the log. Starts it over once it passes 1 MB.
pub fn open() void {
    var path: os.PathBuffer = undefined;
    file = os.Output.append(os.beside(&path, "helicord.log") orelse return, 1 << 20) orelse return;
    if (os.hasEnv("HELICORD_DEV")) mirror = os.Output.stderr();
}

/// HELICORD_DEV is set: dev-only features (inspect.zig) turn on.
pub fn dev() bool {
    return mirror != null;
}

pub fn close() void {
    if (file) |f| f.close();
    file = null;
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    const f = file orelse return;
    var buf: [1024]u8 = undefined;
    const t = os.localTime();
    const line = std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} " ++ fmt ++ os.newline, .{ t.hour, t.minute, t.second, t.ms } ++ args) catch return;
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    defer lock.store(false, .release);
    f.write(line);
    if (mirror) |m| {
        m.write("helicord ");
        m.write(line);
    }
}
