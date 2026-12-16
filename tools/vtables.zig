//! vtables: find Rust trait-object vtables by the size of the type behind them.
//!
//!     vtables <exe> <size> [--align N] [--methods N]
//!
//! A Rust vtable is `[drop_in_place, size, align, method...]`. Every
//! `dyn Trait` for one concrete type shares one vtable, so knowing a type's
//! size (from lab/) and the trait's method count narrows `.rdata` to a handful
//! of candidates. For GPUI elements the trait is `ElementObject` with five
//! methods, and its implementor is `Drawable<E>`.
//!
//! Prints each candidate's address and its method pointers. `drop_in_place`
//! may be null for types without drop glue.

const std = @import("std");
const pe = @import("pe.zig");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);

    var positional: std.ArrayList([]const u8) = .empty;
    var want_align: ?u64 = null;
    var methods: usize = 5;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--align") and i + 1 < args.len) {
            i += 1;
            want_align = try std.fmt.parseInt(u64, args[i], 0);
        } else if (std.mem.eql(u8, args[i], "--methods") and i + 1 < args.len) {
            i += 1;
            methods = try std.fmt.parseInt(usize, args[i], 0);
        } else {
            try positional.append(gpa, args[i]);
        }
    }
    if (positional.items.len != 2) {
        std.debug.print("usage: vtables <exe> <size> [--align N] [--methods N]\n", .{});
        std.process.exit(2);
    }
    const want_size = try std.fmt.parseInt(u64, positional.items[1], 0);

    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, positional.items[0], gpa, .unlimited);
    var img = try pe.Image.parse(gpa, bytes, false);
    defer img.deinit(gpa);

    var buf: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(io, &buf);
    const w = &out.interface;

    var found: usize = 0;
    for (img.sections) |s| {
        if (s.isCode()) continue;
        const data = img.sectionBytes(s);
        var off: usize = 0;
        while (off + (3 + methods) * 8 <= data.len) : (off += 8) {
            const size = std.mem.readInt(u64, data[off + 8 ..][0..8], .little);
            if (size != want_size) continue;
            const alignment = std.mem.readInt(u64, data[off + 16 ..][0..8], .little);
            if (alignment == 0 or alignment > 4096 or !std.math.isPowerOfTwo(alignment)) continue;
            if (want_align) |a| if (alignment != a) continue;
            const drop = std.mem.readInt(u64, data[off..][0..8], .little);
            if (drop != 0 and !isCode(img, drop)) continue;

            var ok = true;
            for (0..methods) |m| {
                const p = std.mem.readInt(u64, data[off + 24 + m * 8 ..][0..8], .little);
                if (!isCode(img, p)) {
                    ok = false;
                    break;
                }
            }
            if (!ok) continue;

            found += 1;
            try w.print("0x{x}\tdrop 0x{x}\talign {d}", .{ img.rvaToVa(s.rva + off), drop, alignment });
            for (0..methods) |m| {
                try w.print("\t0x{x}", .{std.mem.readInt(u64, data[off + 24 + m * 8 ..][0..8], .little)});
            }
            try w.writeByte('\n');
        }
    }
    try w.print("{d} candidates\n", .{found});
    try w.flush();
}

fn isCode(img: pe.Image, va: u64) bool {
    if (va < img.image_base) return false;
    const rva = va - img.image_base;
    for (img.sections) |s| if (s.isCode() and s.containsRva(rva)) return true;
    return false;
}
