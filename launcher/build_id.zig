//! Which Discord a build file is for. Shared by the launcher (which checks the
//! exe it starts), the core (the one it's in) and the installer (the one on
//! disk), so all agree.
//!
//! On Windows, three values from the PE headers must all match the [build]
//! table: pe_hash is the COFF TimeDateStamp, which Discord's reproducible builds
//! fill with a content hash; pe_checksum and size_of_image come from the optional
//! header. On Linux it's gnu_build_id, the linker's hash of the exe. All of it
//! sits in the first page, identical on disk and in memory.

const std = @import("std");

pub const Pe = struct { pe_hash: u64, pe_checksum: u64, size_of_image: u64 };

pub const Identity = union(enum) {
    pe: Pe,
    gnu: [20]u8,

    pub fn eql(a: Identity, b: Identity) bool {
        return std.meta.eql(a, b);
    }

    pub fn format(id: Identity, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (id) {
            .pe => |p| try w.print("pe_hash 0x{x}, checksum 0x{x}, size 0x{x}", .{ p.pe_hash, p.pe_checksum, p.size_of_image }),
            .gnu => |h| try w.print("build id {x}", .{&h}),
        }
    }
};

/// From the first page of an exe (the file's first 4 KB, or the mapped module).
pub fn fromHeaders(headers: []const u8) ?Identity {
    if (headers.len < 0x40) return null;
    if (std.mem.eql(u8, headers[0..2], "MZ")) return fromPe(headers);
    if (std.mem.eql(u8, headers[0..5], "\x7fELF\x02")) return fromElf(headers);
    return null;
}

fn fromPe(headers: []const u8) ?Identity {
    const pe = std.mem.readInt(u32, headers[0x3c..][0..4], .little);
    const opt = @as(usize, pe) + 24;
    if (opt + 68 > headers.len or !std.mem.eql(u8, headers[pe..][0..4], "PE\x00\x00")) return null;
    return .{ .pe = .{
        .pe_hash = std.mem.readInt(u32, headers[pe + 8 ..][0..4], .little),
        .size_of_image = std.mem.readInt(u32, headers[opt + 56 ..][0..4], .little),
        .pe_checksum = std.mem.readInt(u32, headers[opt + 64 ..][0..4], .little),
    } };
}

/// The note named GNU of type 3, through the program headers.
fn fromElf(headers: []const u8) ?Identity {
    const PT_NOTE = 4;
    const NT_GNU_BUILD_ID = 3;
    const phoff = std.math.cast(usize, std.mem.readInt(u64, headers[0x20..][0..8], .little)) orelse return null;
    const phentsize: usize = std.mem.readInt(u16, headers[0x36..][0..2], .little);
    const phnum: usize = std.mem.readInt(u16, headers[0x38..][0..2], .little);
    if (phoff > headers.len or phentsize < 56) return null;
    for (0..phnum) |i| {
        const at = phoff + i * phentsize;
        if (at + 56 > headers.len) return null;
        const ph = headers[at..][0..56];
        if (std.mem.readInt(u32, ph[0..4], .little) != PT_NOTE) continue;
        const off = std.mem.readInt(u64, ph[8..16], .little);
        const len = std.mem.readInt(u64, ph[32..40], .little);
        if (off > headers.len or len > headers.len - off) continue;
        var notes = headers[@intCast(off)..][0..@intCast(len)];
        while (notes.len >= 12) {
            const name_len = std.mem.readInt(u32, notes[0..4], .little);
            const desc_len = std.mem.readInt(u32, notes[4..8], .little);
            const kind = std.mem.readInt(u32, notes[8..12], .little);
            if (name_len > notes.len or desc_len > notes.len) break;
            const desc = 12 + std.mem.alignForward(usize, name_len, 4);
            const end = desc + std.mem.alignForward(usize, desc_len, 4);
            if (end > notes.len) break;
            if (kind == NT_GNU_BUILD_ID and desc_len == 20 and std.mem.eql(u8, notes[12..][0..name_len], "GNU\x00"))
                return .{ .gnu = notes[desc..][0..20].* };
            notes = notes[end..];
        }
    }
    return null;
}

pub const Build = struct {
    id: Identity,
    version: [32]u8 = undefined,
    version_len: usize = 0,

    pub fn versionStr(b: *const Build) []const u8 {
        return b.version[0..b.version_len];
    }
};

/// Reads the [build] table of a build file. Just enough TOML for that table:
/// `key = integer` or `key = "string"`, and comments. [build] comes first in
/// every build file, so a 4 KB prefix is enough.
pub fn parseBuild(text: []const u8) ?Build {
    var b: Build = .{ .id = undefined };
    var pe: Pe = undefined;
    var gnu: ?[20]u8 = null;
    var seen: u3 = 0;
    var in_build = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const hash = std.mem.indexOfScalar(u8, raw, '#') orelse raw.len;
        const line = std.mem.trim(u8, raw[0..hash], " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[') {
            if (in_build) break;
            in_build = std.mem.eql(u8, line, "[build]");
            continue;
        }
        if (!in_build) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, key, "version")) {
            const v = std.mem.trim(u8, value, "\"");
            b.version_len = @min(v.len, b.version.len);
            @memcpy(b.version[0..b.version_len], v[0..b.version_len]);
            continue;
        }
        if (std.mem.eql(u8, key, "gnu_build_id")) {
            var h: [20]u8 = undefined;
            const hex = std.mem.trim(u8, value, "\"");
            if (hex.len != 40) return null;
            _ = std.fmt.hexToBytes(&h, hex) catch return null;
            gnu = h;
            continue;
        }
        const n = std.fmt.parseInt(u64, value, 0) catch continue;
        if (std.mem.eql(u8, key, "pe_hash")) {
            pe.pe_hash = n;
            seen |= 1;
        } else if (std.mem.eql(u8, key, "pe_checksum")) {
            pe.pe_checksum = n;
            seen |= 2;
        } else if (std.mem.eql(u8, key, "size_of_image")) {
            pe.size_of_image = n;
            seen |= 4;
        }
    }
    b.id = if (gnu) |h| .{ .gnu = h } else if (seen == 7) .{ .pe = pe } else return null;
    return b;
}

test "parse the [build] table" {
    const text =
        \\# comment
        \\[build]
        \\version = "2.0.101321"
        \\pe_hash = 0x8ba1fa0c # trailing
        \\pe_checksum = 0x1df2e928
        \\size_of_image = 0x1df38000
        \\rustc = "739adecd"
        \\
        \\[settings.node_size]
        \\pe_hash = 1
    ;
    const b = parseBuild(text).?;
    try std.testing.expectEqual(@as(u64, 0x8ba1fa0c), b.id.pe.pe_hash);
    try std.testing.expectEqual(@as(u64, 0x1df38000), b.id.pe.size_of_image);
    try std.testing.expectEqualStrings("2.0.101321", b.versionStr());
    try std.testing.expect(parseBuild("[build]\nversion = \"x\"\n") == null);
    const linux = parseBuild("[build]\ngnu_build_id = \"e1e97e733f12496139c453c9003739af10b7ee64\"\n").?;
    try std.testing.expectEqual(0xe1, linux.id.gnu[0]);
    try std.testing.expect(!linux.id.eql(b.id));
    try std.testing.expect(parseBuild("[build]\ngnu_build_id = \"e1\"\n") == null);
}

test "the build id of an ELF" {
    var page: [0x200]u8 = @splat(0);
    @memcpy(page[0..5], "\x7fELF\x02");
    page[0x20] = 0x40; // program headers
    page[0x36] = 56;
    page[0x38] = 2;
    page[0x40 + 56] = 4; // the second is PT_NOTE: 0x44 bytes at 0x100
    page[0x40 + 56 + 9] = 1;
    page[0x40 + 56 + 32] = 0x44;
    // A .note.ABI-tag of 16 bytes goes first, then the build id.
    @memcpy(page[0x100..][0..16], "\x04\x00\x00\x00\x10\x00\x00\x00\x01\x00\x00\x00GNU\x00");
    @memcpy(page[0x120..][0..16], "\x04\x00\x00\x00\x14\x00\x00\x00\x03\x00\x00\x00GNU\x00");
    @memset(page[0x130..][0..20], 0xab);
    try std.testing.expectEqual(@as([20]u8, @splat(0xab)), fromHeaders(&page).?.gnu);
    // Cut off, or with a length that runs past the end.
    try std.testing.expectEqual(null, fromHeaders(page[0..0x130]));
    @memset(page[0x104..][0..4], 0xff);
    try std.testing.expectEqual(null, fromHeaders(&page));
}
