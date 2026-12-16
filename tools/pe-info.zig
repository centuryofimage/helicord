//! pe-info: how an exe loads, from its headers.
//!
//!     pe-info <exe>
//!
//! Prints the identity fields builds/*.toml uses, DllCharacteristics,
//! DependentLoadFlags and the imported DLLs. Rerun it on each new Phoenix
//! build: a change in the load flags or imports changes how helicord can load.

const std = @import("std");
const pe = @import("pe.zig");

const dll_flags = [_]struct { bit: u16, name: []const u8 }{
    .{ .bit = 0x0020, .name = "HIGH_ENTROPY_VA" },
    .{ .bit = 0x0040, .name = "DYNAMIC_BASE" },
    .{ .bit = 0x0080, .name = "FORCE_INTEGRITY" },
    .{ .bit = 0x0100, .name = "NX_COMPAT" },
    .{ .bit = 0x0200, .name = "NO_ISOLATION" },
    .{ .bit = 0x0400, .name = "NO_SEH" },
    .{ .bit = 0x4000, .name = "GUARD_CF" },
    .{ .bit = 0x8000, .name = "TERMINAL_SERVER_AWARE" },
};

const search_flags = [_]struct { bit: u16, name: []const u8 }{
    .{ .bit = 0x0100, .name = "SEARCH_DLL_LOAD_DIR" },
    .{ .bit = 0x0200, .name = "SEARCH_APPLICATION_DIR" },
    .{ .bit = 0x0400, .name = "SEARCH_USER_DIRS" },
    .{ .bit = 0x0800, .name = "SEARCH_SYSTEM32" },
    .{ .bit = 0x1000, .name = "SEARCH_DEFAULT_DIRS" },
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len != 2) {
        std.debug.print("usage: pe-info <exe>\n", .{});
        std.process.exit(2);
    }

    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, args[1], gpa, .unlimited);
    var img = try pe.Image.parse(gpa, bytes, false);
    defer img.deinit(gpa);

    var buf: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(io, &buf);
    const w = &out.interface;
    defer w.flush() catch {};

    const pe_off = std.mem.readInt(u32, bytes[0x3c..][0..4], .little);
    const opt = pe_off + 24;
    try w.print("pe_hash        0x{x}\n", .{std.mem.readInt(u32, bytes[pe_off + 8 ..][0..4], .little)});
    try w.print("pe_checksum    0x{x}\n", .{std.mem.readInt(u32, bytes[opt + 64 ..][0..4], .little)});
    try w.print("size_of_image  0x{x}\n", .{std.mem.readInt(u32, bytes[opt + 56 ..][0..4], .little)});

    try w.print("dll_characteristics 0x{x}", .{img.dll_characteristics});
    for (dll_flags) |f| if (img.dll_characteristics & f.bit != 0) try w.print(" {s}", .{f.name});
    try w.writeByte('\n');

    if (img.dependentLoadFlags()) |flags| {
        try w.print("dependent_load_flags 0x{x}", .{flags});
        for (search_flags) |f| if (flags & f.bit != 0) try w.print(" {s}", .{f.name});
        if (flags == 0) try w.writeAll(" (standard search order)");
        try w.writeByte('\n');
    } else {
        try w.writeAll("dependent_load_flags absent\n");
    }

    inline for (.{ .imports, .delay_imports }) |which| {
        var it = img.importedDlls(which);
        var n: usize = 0;
        try w.print("{s}:", .{@tagName(which)});
        while (it.next()) |name| : (n += 1) try w.print(" {s}", .{name});
        try w.print("{s}\n", .{if (n == 0) " none" else ""});
    }
}
