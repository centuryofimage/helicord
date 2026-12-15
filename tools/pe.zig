//! Minimal PE32+ reader: sections, data directories, the exception table,
//! imports and the load-config fields that decide how an exe loads its DLLs.
//!
//! Works on a file read from disk or on an image the Windows loader already
//! mapped, so the injected core can reuse it against its own process.

const std = @import("std");

pub const Section = struct {
    name: []const u8,
    rva: u32,
    virtual_size: u32,
    raw_offset: u32,
    raw_size: u32,
    characteristics: u32,

    const mem_execute = 0x2000_0000;

    pub fn isCode(s: Section) bool {
        return s.characteristics & mem_execute != 0;
    }

    pub fn containsRva(s: Section, rva: u64) bool {
        return rva >= s.rva and rva < @as(u64, s.rva) + s.virtual_size;
    }
};

/// One entry of the .pdata table. Every non-leaf function, and every
/// separated chunk of one, has an entry.
pub const RuntimeFunction = extern struct {
    begin: u32,
    end: u32,
    unwind: u32,
};

pub const Image = struct {
    bytes: []const u8,
    mapped: bool,
    image_base: u64,
    /// IMAGE_DLLCHARACTERISTICS_*: ASLR, NX, CFG (0x4000), FORCE_INTEGRITY (0x80).
    dll_characteristics: u16,
    /// Offset of the first data directory entry, and how many there are.
    dirs_at: usize,
    dir_count: u32,
    sections: []Section,
    pdata: []align(1) const RuntimeFunction,

    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8, mapped: bool) !Image {
        if (bytes.len < 0x40 or !std.mem.eql(u8, bytes[0..2], "MZ")) return error.NotPe;
        const pe = read(u32, bytes, 0x3c) orelse return error.NotPe;
        if (pe + 24 > bytes.len or !std.mem.eql(u8, bytes[pe..][0..4], "PE\x00\x00")) return error.NotPe;

        const coff = pe + 4;
        const section_count = read(u16, bytes, coff + 2).?;
        const optional_size = read(u16, bytes, coff + 16).?;
        const opt = coff + 20;
        if (read(u16, bytes, opt) != 0x20b) return error.NotPe32Plus;

        const image_base = read(u64, bytes, opt + 24) orelse return error.Truncated;
        const dir_count = read(u32, bytes, opt + 108) orelse return error.Truncated;

        const sections = try gpa.alloc(Section, section_count);
        errdefer gpa.free(sections);
        const table = opt + optional_size;
        for (sections, 0..) |*s, i| {
            const at = table + i * 40;
            if (at + 40 > bytes.len) return error.Truncated;
            const raw_name = bytes[at..][0..8];
            s.* = .{
                .name = raw_name[0 .. std.mem.indexOfScalar(u8, raw_name, 0) orelse 8],
                .virtual_size = read(u32, bytes, at + 8).?,
                .rva = read(u32, bytes, at + 12).?,
                .raw_size = read(u32, bytes, at + 16).?,
                .raw_offset = read(u32, bytes, at + 20).?,
                .characteristics = read(u32, bytes, at + 36).?,
            };
        }

        var img: Image = .{
            .bytes = bytes,
            .mapped = mapped,
            .image_base = image_base,
            .dll_characteristics = read(u16, bytes, opt + 70) orelse return error.Truncated,
            .dirs_at = opt + 112,
            .dir_count = dir_count,
            .sections = sections,
            .pdata = &.{},
        };

        if (img.directory(.exception)) |data|
            img.pdata = std.mem.bytesAsSlice(RuntimeFunction, data[0 .. data.len - data.len % @sizeOf(RuntimeFunction)]);
        return img;
    }

    pub fn deinit(img: *Image, gpa: std.mem.Allocator) void {
        gpa.free(img.sections);
    }

    pub fn offsetOf(img: Image, rva: u64) ?usize {
        if (img.mapped) return if (rva < img.bytes.len) @intCast(rva) else null;
        for (img.sections) |s| {
            if (!s.containsRva(rva)) continue;
            const delta = rva - s.rva;
            if (delta >= s.raw_size) return null; // zero-fill tail, not in the file
            return s.raw_offset + @as(usize, @intCast(delta));
        }
        return null;
    }

    /// The bytes of a section that are actually backed by data.
    pub fn sectionBytes(img: Image, s: Section) []const u8 {
        if (img.mapped) {
            const end = @min(@as(usize, s.rva) + s.virtual_size, img.bytes.len);
            return img.bytes[s.rva..end];
        }
        const len = @min(s.raw_size, s.virtual_size);
        const end = @min(@as(usize, s.raw_offset) + len, img.bytes.len);
        return img.bytes[s.raw_offset..end];
    }

    pub const Directory = enum(u32) {
        exports = 0,
        imports = 1,
        exception = 3,
        load_config = 10,
        delay_imports = 13,
    };

    /// The bytes a data directory points at, or null when it's absent or
    /// falls outside the file.
    pub fn directory(img: Image, which: Directory) ?[]const u8 {
        const index = @intFromEnum(which);
        if (index >= img.dir_count) return null;
        const at = img.dirs_at + index * 8;
        const rva = read(u32, img.bytes, at) orelse return null;
        const size = read(u32, img.bytes, at + 4) orelse return null;
        if (rva == 0 or size == 0) return null;
        const off = img.offsetOf(rva) orelse return null;
        if (off + size > img.bytes.len) return null;
        return img.bytes[off..][0..size];
    }

    /// LOAD_LIBRARY_SEARCH_* flags the loader applies to the image's own
    /// imports (IMAGE_LOAD_CONFIG_DIRECTORY64.DependentLoadFlags, offset 0x4E).
    /// 0x800 means System32 only: DLLs next to the exe are never picked up.
    pub fn dependentLoadFlags(img: Image) ?u16 {
        const lc = img.directory(.load_config) orelse return null;
        // The directory's own Size field says which fields this image has.
        const size = read(u32, lc, 0) orelse return null;
        if (size < 0x50) return null;
        return read(u16, lc, 0x4e);
    }

    /// RVA of an export by name. Forwarded exports aren't followed.
    pub fn exportRva(img: Image, name: []const u8) ?u32 {
        const ed = img.directory(.exports) orelse return null;
        const count = read(u32, ed, 24) orelse return null;
        const functions = img.offsetOf(read(u32, ed, 28) orelse return null) orelse return null;
        const names = img.offsetOf(read(u32, ed, 32) orelse return null) orelse return null;
        const ordinals = img.offsetOf(read(u32, ed, 36) orelse return null) orelse return null;
        for (0..count) |i| {
            const name_rva = read(u32, img.bytes, names + i * 4) orelse return null;
            const n = img.stringAt(name_rva) orelse continue;
            if (!std.mem.eql(u8, n, name)) continue;
            const ordinal = read(u16, img.bytes, ordinals + i * 2) orelse return null;
            return read(u32, img.bytes, functions + @as(usize, ordinal) * 4);
        }
        return null;
    }

    /// The NUL-terminated string at `rva`.
    pub fn stringAt(img: Image, rva: u32) ?[]const u8 {
        const off = img.offsetOf(rva) orelse return null;
        const rest = img.bytes[off..];
        return rest[0 .. std.mem.indexOfScalar(u8, rest, 0) orelse return null];
    }

    pub const ImportIterator = struct {
        img: Image,
        table: []const u8,
        stride: usize,
        name_at: usize,
        i: usize = 0,

        pub fn next(it: *ImportIterator) ?[]const u8 {
            const at = it.i * it.stride;
            if (at + it.stride > it.table.len) return null;
            const name_rva = read(u32, it.table, at + it.name_at) orelse return null;
            if (name_rva == 0) return null;
            it.i += 1;
            return it.img.stringAt(name_rva) orelse "?";
        }
    };

    /// DLL names in the import table, or the delay-load table.
    pub fn importedDlls(img: Image, which: enum { imports, delay_imports }) ImportIterator {
        return switch (which) {
            .imports => .{ .img = img, .table = img.directory(.imports) orelse &.{}, .stride = 20, .name_at = 12 },
            .delay_imports => .{ .img = img, .table = img.directory(.delay_imports) orelse &.{}, .stride = 32, .name_at = 4 },
        };
    }

    pub fn rvaToVa(img: Image, rva: u64) u64 {
        return img.image_base + rva;
    }

    /// The function containing `rva`, following chained unwind info back to
    /// the primary entry. LLVM splits cold paths into separate chunks, and
    /// a reference from a cold chunk should name the function it belongs to.
    pub fn functionAt(img: Image, rva: u32) ?RuntimeFunction {
        var lo: usize = 0;
        var hi: usize = img.pdata.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (img.pdata[mid].begin <= rva) lo = mid + 1 else hi = mid;
        }
        if (lo == 0) return null;
        var entry = img.pdata[lo - 1];
        if (rva >= entry.end) return null; // leaf function with no .pdata entry

        var hops: u8 = 0;
        while (hops < 32) : (hops += 1) {
            entry = img.parentOf(entry) orelse break;
        }
        return entry;
    }

    fn parentOf(img: Image, entry: RuntimeFunction) ?RuntimeFunction {
        // Low bit set: the unwind field points straight at another entry.
        if (entry.unwind & 1 != 0) return img.readEntry(entry.unwind & ~@as(u32, 1));

        const off = img.offsetOf(entry.unwind) orelse return null;
        if (off + 4 > img.bytes.len) return null;
        const flags = img.bytes[off] >> 3;
        const chain_info = 0x4;
        if (flags & chain_info == 0) return null;
        const code_count: usize = img.bytes[off + 2];
        // Unwind codes are 2 bytes each, padded to an even count.
        const chained_rva = entry.unwind + 4 + ((code_count + 1) & ~@as(usize, 1)) * 2;
        return img.readEntry(@intCast(chained_rva));
    }

    fn readEntry(img: Image, rva: u32) ?RuntimeFunction {
        const off = img.offsetOf(rva) orelse return null;
        if (off + @sizeOf(RuntimeFunction) > img.bytes.len) return null;
        return std.mem.bytesToValue(RuntimeFunction, img.bytes[off..][0..@sizeOf(RuntimeFunction)]);
    }
};

fn read(comptime T: type, bytes: []const u8, at: usize) ?T {
    if (at + @sizeOf(T) > bytes.len) return null;
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}
