//! One view of a Windows (PE) or Linux (ELF) x86_64 executable: sections by
//! address, pointers in data filled in, and where functions start and end.
//! For tools that should work on every platform's Phoenix.

const std = @import("std");
const pe = @import("pe.zig");

pub const Section = struct { va: u64, bytes: []u8, code: bool };

/// A piece of code from the unwind tables. `function` is the start of the
/// function it belongs to: LLVM moves cold paths into pieces of their own.
/// Windows links those back; in an ELF file each stands alone.
pub const Piece = struct { begin: u64, end: u64, function: u64 };

pub const Branch = struct { dest: u64, call: bool };

pub const Binary = struct {
    sections: []Section,
    /// Sorted by `begin`.
    pieces: []Piece,

    pub fn parse(gpa: std.mem.Allocator, bytes: []u8) !Binary {
        if (std.mem.startsWith(u8, bytes, "MZ")) return parsePe(gpa, bytes);
        if (std.mem.startsWith(u8, bytes, "\x7fELF")) return parseElf(gpa, bytes);
        return error.UnknownFormat;
    }

    pub fn pieceAt(b: Binary, va: u64) ?Piece {
        var lo: usize = 0;
        var hi: usize = b.pieces.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (b.pieces[mid].begin <= va) lo = mid + 1 else hi = mid;
        }
        if (lo == 0) return null;
        const p = b.pieces[lo - 1];
        return if (va < p.end) p else null;
    }

    pub fn isCode(b: Binary, va: u64) bool {
        for (b.sections) |s| if (s.code and va >= s.va and va - s.va < s.bytes.len) return true;
        return false;
    }

    /// Where an instruction goes whose 4-byte displacement is at `at` in a code
    /// section, if it's a call or a jump. Linux builds call most functions
    /// through a pointer in data, which the loader would have filled in.
    pub fn branchAt(b: Binary, s: Section, at: usize) ?Branch {
        const disp = std.mem.readInt(i32, s.bytes[at..][0..4], .little);
        const dest = (s.va + at + 4) +% @as(u64, @bitCast(@as(i64, disp)));
        switch (s.bytes[at - 1]) {
            0xe8 => return .{ .dest = dest, .call = true },
            0xe9 => return .{ .dest = dest, .call = false },
            0x15, 0x25 => |modrm| {
                if (at < 2 or s.bytes[at - 2] != 0xff) return null;
                const slot = b.bytesAt(dest, 8) orelse return null;
                return .{ .dest = std.mem.readInt(u64, slot[0..8], .little), .call = modrm == 0x15 };
            },
            else => return null,
        }
    }

    /// The bytes at an address, from any section.
    pub fn bytesAt(b: Binary, va: u64, len: u64) ?[]const u8 {
        for (b.sections) |s| {
            if (va < s.va or va - s.va >= s.bytes.len) continue;
            const rest = s.bytes[va - s.va ..];
            return if (len <= rest.len) rest[0..len] else null;
        }
        return null;
    }
};

fn byBegin(_: void, a: Piece, b: Piece) bool {
    return a.begin < b.begin;
}

fn parsePe(gpa: std.mem.Allocator, bytes: []u8) !Binary {
    const img = try pe.Image.parse(gpa, bytes, false);
    var sections: std.ArrayList(Section) = .empty;
    for (img.sections) |s| {
        const len = img.sectionBytes(s).len;
        if (len > 0) try sections.append(gpa, .{ .va = img.rvaToVa(s.rva), .bytes = bytes[s.raw_offset..][0..len], .code = s.isCode() });
    }
    const pieces = try gpa.alloc(Piece, img.pdata.len);
    for (img.pdata, pieces) |e, *p| {
        const f = img.functionAt(e.begin) orelse e;
        p.* = .{ .begin = img.rvaToVa(e.begin), .end = img.rvaToVa(e.end), .function = img.rvaToVa(f.begin) };
    }
    std.mem.sort(Piece, pieces, {}, byBegin);
    return .{ .sections = sections.items, .pieces = pieces };
}

fn read(comptime T: type, bytes: []const u8, at: u64) !T {
    if (at + @sizeOf(T) > bytes.len) return error.Truncated;
    return std.mem.readInt(T, bytes[@intCast(at)..][0..@sizeOf(T)], .little);
}

fn parseElf(gpa: std.mem.Allocator, bytes: []u8) !Binary {
    if (try read(u16, bytes, 0x12) != 62) return error.NotX86_64;
    const table = try read(u64, bytes, 0x28);
    const size = try read(u16, bytes, 0x3a);
    const count = try read(u16, bytes, 0x3c);
    const name_index = try read(u16, bytes, 0x3e);
    const names = try read(u64, bytes, table + @as(u64, size) * name_index + 0x18);

    var sections: std.ArrayList(Section) = .empty;
    var relocations: []const u8 = &.{};
    var unwind: Section = .{ .va = 0, .bytes = &.{}, .code = false };
    for (0..count) |i| {
        const at = table + size * i;
        const kind = try read(u32, bytes, at + 4);
        const flags = try read(u64, bytes, at + 8);
        const va = try read(u64, bytes, at + 0x10);
        const offset = try read(u64, bytes, at + 0x18);
        const len = try read(u64, bytes, at + 0x20);
        const nobits = 8;
        if (flags & 2 == 0 or kind == nobits or len == 0) continue; // not loaded, or not in the file
        if (offset + len > bytes.len) return error.Truncated;
        const data = bytes[@intCast(offset)..][0..@intCast(len)];
        const from = names + try read(u32, bytes, at);
        const name = std.mem.sliceTo(bytes[@intCast(from)..], 0);
        if (std.mem.eql(u8, name, ".rela.dyn")) relocations = data;
        const s: Section = .{ .va = va, .bytes = data, .code = flags & 4 != 0 };
        if (std.mem.eql(u8, name, ".eh_frame")) unwind = s;
        try sections.append(gpa, s);
    }
    const b: Binary = .{ .sections = sections.items, .pieces = try readUnwind(gpa, unwind) };

    // The file has zeros where the loader puts pointers; the values are here.
    var r: usize = 0;
    while (r + 24 <= relocations.len) : (r += 24) {
        const relative = 8;
        if (try read(u64, relocations, r + 8) != relative) continue;
        const target = try read(u64, relocations, r);
        for (b.sections) |s| {
            if (target < s.va or target + 8 > s.va + s.bytes.len) continue;
            std.mem.writeInt(u64, s.bytes[@intCast(target - s.va)..][0..8], try read(u64, relocations, r + 16), .little);
            break;
        }
    }
    return b;
}

/// Function ranges from .eh_frame. Only the pointer encoding LLVM uses on
/// x86_64 (pc-relative, 4 bytes) is read.
fn readUnwind(gpa: std.mem.Allocator, s: Section) ![]Piece {
    var out: std.ArrayList(Piece) = .empty;
    var at: usize = 0;
    while (at + 8 <= s.bytes.len) {
        const len = try read(u32, s.bytes, at);
        if (len == 0) {
            at += 4;
            continue;
        }
        if (len == 0xffffffff) return error.UnsupportedUnwind;
        const id = try read(u32, s.bytes, at + 4);
        if (id != 0) { // 0 is a header shared by the entries after it
            const field = s.va + at + 8;
            const begin = field +% @as(u64, @bitCast(@as(i64, try read(i32, s.bytes, at + 8))));
            const length = try read(u32, s.bytes, at + 12);
            if (length > 0) try out.append(gpa, .{ .begin = begin, .end = begin + length, .function = begin });
        }
        at += 4 + @as(usize, len);
    }
    std.mem.sort(Piece, out.items, {}, byBegin);
    return out.items;
}
