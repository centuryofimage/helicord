//! fn-refs: list the strings, panic locations and functions a function refers to.
//!
//!     fn-refs [--depth N] <exe> <address>...
//!
//! The reverse of anchor-scan. Given a function, it reports what the
//! function's code points at, so an unnamed renderer can be identified by
//! the setting keys, translation keys and source paths it uses. Direct calls
//! are followed N levels deep (default 1), because Rust code often wraps the
//! interesting body in a thin shim.
//!
//! There is no disassembler here. The scan looks for RIP-relative operands
//! and call/jmp rel32 at every byte offset, the same way anchor-scan does, so
//! a misaligned match can produce a junk row. Junk rarely decodes as a valid
//! string, and anything else is marked "data".
//!
//! Output is TSV: depth, function, site, kind, target, what.

const std = @import("std");
const pe = @import("pe.zig");

const usage =
    \\usage: fn-refs [--depth N] <exe> <address>...
    \\
;

/// How far to scan a function with no .pdata entry (a leaf) before giving up.
const leaf_limit = 0x400;
/// Longest string preview printed.
const preview_max = 120;

const Work = struct { va: u64, depth: u32 };

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);

    var max_depth: u32 = 1;
    var positional: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--depth") and i + 1 < args.len) {
            i += 1;
            max_depth = try std.fmt.parseInt(u32, args[i], 10);
        } else {
            try positional.append(gpa, args[i]);
        }
    }
    if (positional.items.len < 2) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }

    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, positional.items[0], gpa, .unlimited);
    var img = try pe.Image.parse(gpa, bytes, false);
    defer img.deinit(gpa);

    var buf: [64 * 1024]u8 = undefined;
    var file_writer: std.Io.File.Writer = .init(.stdout(), io, &buf);
    const out = &file_writer.interface;
    try out.print("depth\tfunction\tsite\tkind\ttarget\twhat\n", .{});

    var queue: std.ArrayList(Work) = .empty;
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (positional.items[1..]) |q| {
        const va = parseAddress(q) orelse {
            std.debug.print("not an address: {s}\n", .{q});
            continue;
        };
        try queue.append(gpa, .{ .va = va, .depth = 0 });
        try seen.put(gpa, va, {});
    }

    var qi: usize = 0;
    while (qi < queue.items.len) : (qi += 1) {
        const w = queue.items[qi];
        const range = functionRange(img, w.va) orelse {
            std.debug.print("no code at 0x{x}\n", .{w.va});
            continue;
        };
        const code_off = img.offsetOf(range.lo - img.image_base) orelse continue;
        const len: usize = @intCast(range.hi - range.lo);
        if (code_off + len > img.bytes.len) continue;
        const code = img.bytes[code_off..][0..len];

        var p: usize = 2;
        while (p + 4 <= code.len) : (p += 1) {
            const op = code[p - 1];
            const is_call = op == 0xe8;
            const is_jmp = op == 0xe9;
            if (op & 0xc7 != 0x05 and !is_call and !is_jmp) continue;
            const disp = std.mem.readInt(i32, code[p..][0..4], .little);
            const site = range.lo + p;
            const dest: u64 = @bitCast(@as(i64, @intCast(site + 4)) + disp);

            if (is_call or is_jmp) {
                // Only count it if it lands on a function start, which filters
                // out most stray 0xe8/0xe9 bytes inside other instructions.
                if (!isFunctionStart(img, dest)) continue;
                try out.print("{d}\t0x{x}\t0x{x}\t{s}\t0x{x}\t\n", .{ w.depth, w.va, site, if (is_call) "call" else "jmp", dest });
                if (w.depth < max_depth) {
                    const gop = try seen.getOrPut(gpa, dest);
                    if (!gop.found_existing) try queue.append(gpa, .{ .va = dest, .depth = w.depth + 1 });
                }
                continue;
            }

            const sec = sectionOf(img, dest) orelse continue;
            if (sec.isCode()) {
                // lea of a function: a callback or a vtable-less fn pointer.
                if (isFunctionStart(img, dest)) {
                    try out.print("{d}\t0x{x}\t0x{x}\tfnptr\t0x{x}\t\n", .{ w.depth, w.va, site, dest });
                    if (w.depth < max_depth) {
                        const gop = try seen.getOrPut(gpa, dest);
                        if (!gop.found_existing) try queue.append(gpa, .{ .va = dest, .depth = w.depth + 1 });
                    }
                }
                continue;
            }
            try out.print("{d}\t0x{x}\t0x{x}\t", .{ w.depth, w.va, site });
            try describe(out, img, dest, immediateAfter(code, p + 4));
            try out.print("\n", .{});
        }
    }
    try out.flush();
}

const Range = struct { lo: u64, hi: u64 };

fn functionRange(img: pe.Image, va: u64) ?Range {
    const rva: u32 = @intCast(va - img.image_base);
    if (img.functionAt(rva)) |f| {
        // functionAt returns the primary chunk; start from va in case it is
        // a tail inside a bigger function.
        return .{ .lo = va, .hi = @max(va, img.rvaToVa(f.end)) };
    }
    // A leaf: scan until the int3 padding that follows it.
    const off = img.offsetOf(rva) orelse return null;
    var end: usize = off;
    while (end < img.bytes.len and end - off < leaf_limit) : (end += 1) {
        if (img.bytes[end] == 0xcc and end + 1 < img.bytes.len and img.bytes[end + 1] == 0xcc) break;
    }
    return .{ .lo = va, .hi = va + (end - off) };
}

fn isFunctionStart(img: pe.Image, va: u64) bool {
    if (va < img.image_base) return false;
    const rva: u32 = @intCast(va - img.image_base);
    const sec = sectionOf(img, va) orelse return false;
    if (!sec.isCode()) return false;
    if (img.functionAt(rva)) |f| return f.begin == rva;
    // Leaf functions have no .pdata. Accept them if padding precedes them.
    const off = img.offsetOf(rva) orelse return false;
    return off > 0 and img.bytes[off - 1] == 0xcc;
}

fn sectionOf(img: pe.Image, va: u64) ?pe.Section {
    if (va < img.image_base) return null;
    const rva = va - img.image_base;
    for (img.sections) |s| if (s.containsRva(rva)) return s;
    return null;
}

/// Print kind, target and a preview. Rust strings come as a &str record
/// (pointer + length), a panic Location (&str + line + column), or a bare
/// pointer into packed text whose length lives in a register we can't see.
fn describe(out: *std.Io.Writer, img: pe.Image, va: u64, len_hint: ?u32) !void {
    if (strRecord(img, va)) |s| {
        if (read(u32, img, va + 16)) |line| {
            const col = read(u32, img, va + 20).?;
            if (line > 0 and line < 100_000 and col > 0 and col < 1000 and looksLikePath(s)) {
                try out.print("loc\t0x{x}\t{s}:{d}:{d}", .{ va, s, line, col });
                return;
            }
        }
        try out.print("str\t0x{x}\t", .{va});
        try printPreview(out, s);
        return;
    }
    const off = img.offsetOf(va - img.image_base) orelse {
        try out.print("data\t0x{x}\t", .{va});
        return;
    };
    var n: usize = 0;
    while (off + n < img.bytes.len and n < preview_max and isText(img.bytes[off + n])) n += 1;
    if (len_hint) |len| {
        if (len > 0 and len <= n) {
            try out.print("text\t0x{x}\t", .{va});
            try printPreview(out, img.bytes[off..][0..len]);
            return;
        }
    }
    if (n >= 4) {
        try out.print("text\t0x{x}\t", .{va});
        try printPreview(out, img.bytes[off..][0..n]);
    } else {
        try out.print("data\t0x{x}\t", .{va});
    }
}

/// The length of a packed literal is usually loaded into a register right
/// after its address: `lea rdx, [rip+s]; mov r8d, len`. Look a few bytes
/// ahead for a `mov r32, imm32` with a plausible length. This is a guess, and
/// a wrong one only shortens or lengthens the preview.
fn immediateAfter(code: []const u8, at: usize) ?u32 {
    var p = at;
    const stop = @min(code.len, at + 16);
    while (p + 5 <= stop) : (p += 1) {
        // push imm8; pop reg. LLVM uses it for small constants when optimizing for size.
        if (code[p] == 0x6a and p + 3 <= code.len) {
            const pop = if (code[p + 2] == 0x41 and p + 4 <= code.len) code[p + 3] else code[p + 2];
            if (pop >= 0x58 and pop <= 0x5f and code[p + 1] > 0 and code[p + 1] < 0x80) return code[p + 1];
        }
        const rex = code[p] == 0x41;
        const op_at = if (rex) p + 1 else p;
        if (op_at + 5 > code.len) break;
        const op = code[op_at];
        if (op >= 0xb8 and op <= 0xbf) {
            const imm = std.mem.readInt(u32, code[op_at + 1 ..][0..4], .little);
            if (imm > 0 and imm <= 4096) return imm;
            return null;
        }
    }
    return null;
}

fn strRecord(img: pe.Image, va: u64) ?[]const u8 {
    const ptr = read(u64, img, va) orelse return null;
    const len = read(u64, img, va + 8) orelse return null;
    if (len == 0 or len > 4096 or ptr < img.image_base) return null;
    const off = img.offsetOf(ptr - img.image_base) orelse return null;
    if (off + len > img.bytes.len) return null;
    const s = img.bytes[off..][0..@intCast(len)];
    for (s) |c| if (!isText(c)) return null;
    return s;
}

fn looksLikePath(s: []const u8) bool {
    return std.mem.endsWith(u8, s, ".rs");
}

fn isText(c: u8) bool {
    return (c >= 0x20 and c != 0x7f) or c == '\n' or c == '\t';
}

fn printPreview(out: *std.Io.Writer, s: []const u8) !void {
    const n = @min(s.len, preview_max);
    for (s[0..n]) |c| {
        switch (c) {
            '\n' => try out.writeAll("\\n"),
            '\t' => try out.writeAll("\\t"),
            else => try out.writeByte(c),
        }
    }
    if (s.len > n) try out.writeAll("...");
}

fn read(comptime T: type, img: pe.Image, va: u64) ?T {
    if (va < img.image_base) return null;
    const off = img.offsetOf(va - img.image_base) orelse return null;
    if (off + @sizeOf(T) > img.bytes.len) return null;
    return std.mem.readInt(T, img.bytes[off..][0..@sizeOf(T)], .little);
}

fn parseAddress(q: []const u8) ?u64 {
    const s = if (std.mem.startsWith(u8, q, "0x")) q[2..] else q;
    return std.fmt.parseInt(u64, s, 16) catch null;
}
