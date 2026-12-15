//! Which Discord.exe a build file is for. Shared by the launcher (which checks the
//! running exe) and the installer (which checks the exe on disk), so both agree.
//!
//! Three values from the PE headers must all match the [build] table:
//! pe_hash is the COFF TimeDateStamp, which Discord's reproducible builds fill
//! with a content hash; pe_checksum and size_of_image come from the optional
//! header. All three sit in the first page, identical on disk and in memory.

const std = @import("std");

pub const Identity = struct {
    pe_hash: u64,
    pe_checksum: u64,
    size_of_image: u64,

    pub fn eql(a: Identity, b: Identity) bool {
        return a.pe_hash == b.pe_hash and a.pe_checksum == b.pe_checksum and a.size_of_image == b.size_of_image;
    }
};

/// From the first page of a PE image (the file's first 4 KB, or the mapped module).
pub fn fromHeaders(headers: []const u8) ?Identity {
    if (headers.len < 0x40 or !std.mem.eql(u8, headers[0..2], "MZ")) return null;
    const pe = std.mem.readInt(u32, headers[0x3c..][0..4], .little);
    const opt = pe + 24;
    if (opt + 68 > headers.len or !std.mem.eql(u8, headers[pe..][0..4], "PE\x00\x00")) return null;
    return .{
        .pe_hash = std.mem.readInt(u32, headers[pe + 8 ..][0..4], .little),
        .size_of_image = std.mem.readInt(u32, headers[opt + 56 ..][0..4], .little),
        .pe_checksum = std.mem.readInt(u32, headers[opt + 64 ..][0..4], .little),
    };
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
    var b: Build = .{ .id = .{ .pe_hash = 0, .pe_checksum = 0, .size_of_image = 0 } };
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
        const n = std.fmt.parseInt(u64, value, 0) catch continue;
        if (std.mem.eql(u8, key, "pe_hash")) {
            b.id.pe_hash = n;
            seen |= 1;
        } else if (std.mem.eql(u8, key, "pe_checksum")) {
            b.id.pe_checksum = n;
            seen |= 2;
        } else if (std.mem.eql(u8, key, "size_of_image")) {
            b.id.size_of_image = n;
            seen |= 4;
        }
    }
    return if (seen == 7) b else null;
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
    try std.testing.expectEqual(@as(u64, 0x8ba1fa0c), b.id.pe_hash);
    try std.testing.expectEqual(@as(u64, 0x1df38000), b.id.size_of_image);
    try std.testing.expectEqualStrings("2.0.101321", b.versionStr());
    try std.testing.expect(parseBuild("[build]\nversion = \"x\"\n") == null);
}
