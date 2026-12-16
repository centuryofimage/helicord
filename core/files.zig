//! Files beside our library (%APPDATA%\helicord when installed on Windows): the
//! only place the core reads or writes.

const std = @import("std");
const os = @import("os");

pub fn exists(name: []const u8) bool {
    var path: os.PathBuffer = undefined;
    return os.exists(os.beside(&path, name) orelse return false);
}

/// The whole file, or null if it isn't there or is larger than `max`.
pub fn read(gpa: std.mem.Allocator, name: []const u8, max: usize) ?[]u8 {
    var path: os.PathBuffer = undefined;
    return os.readFile(gpa, os.beside(&path, name) orelse return null, max);
}

pub fn remove(name: []const u8) void {
    var path: os.PathBuffer = undefined;
    os.removeFile(os.beside(&path, name) orelse return);
}

/// Replace the file in one step: write `<name>.tmp`, then rename it over, so
/// a crash halfway leaves the old one.
pub fn write(name: []const u8, data: []const u8) bool {
    var tmp_name: [80]u8 = undefined;
    const tmp = std.fmt.bufPrint(&tmp_name, "{s}.tmp", .{name}) catch return false;
    var from_buf: os.PathBuffer = undefined;
    var to_buf: os.PathBuffer = undefined;
    const from = os.beside(&from_buf, tmp) orelse return false;
    const to = os.beside(&to_buf, name) orelse return false;
    return os.writeFile(from, data) and os.renameFile(from, to);
}
