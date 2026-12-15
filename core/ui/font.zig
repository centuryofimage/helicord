//! Bitmap fonts for our UI, parsed from X11 PCF files at compile time.
//!
//! Only what drawing needs survives: for each printable ASCII character, its
//! advance, offsets, one bitmask per row (bit 0 is the leftmost pixel), and
//! the same pixels as a few rectangles: runs in a row, merged down while the
//! rows below repeat them. Text is drawn as those rectangles through
//! paint_quad (element.zig), so it needs nothing from GPUI's text system.
//!
//! Fonts: ProFont (MIT, core/ui/fonts/LICENSE-ProFont), Gareth Redman, Carl
//! Osterwald, Stephen C. Gilardi, Andrew Welch; X11 build by Gareth Redman.

const std = @import("std");

pub const first = ' ';
pub const last = '~';

pub const Glyph = struct {
    advance: u8,
    /// Pixels from the pen position to the bitmap's left edge.
    left: i8,
    /// Rows above the baseline (the bitmap's top row is at baseline - ascent).
    ascent: i8,
    rows: []const u32,
    rects: []const Rect,
};

/// In glyph pixels, from the bitmap's top left.
pub const Rect = struct { x: u8, y: u8, w: u8, h: u8 };

pub const Font = struct {
    ascent: u8,
    descent: u8,
    glyphs: [last - first + 1]Glyph,

    pub fn lineHeight(self: *const Font) u8 {
        return self.ascent + self.descent;
    }

    pub fn glyph(self: *const Font, c: u8) *const Glyph {
        const i = if (c < first or c > last) '?' - first else c - first;
        return &self.glyphs[i];
    }

    pub fn width(self: *const Font, text: []const u8) u32 {
        var w: u32 = 0;
        for (text) |c| w += self.glyph(c).advance;
        return w;
    }
};

pub const small = parse(@embedFile("fonts/ProFont_r400-12.pcf"));
pub const large = parse(@embedFile("fonts/ProFont_r400-22.pcf"));

// PCF table types and format bits.
const t_accelerators = 1 << 1;
const t_metrics = 1 << 2;
const t_bitmaps = 1 << 3;
const t_encodings = 1 << 5;
const f_compressed_metrics = 0x100;
const f_msbyte = 1 << 2;
const f_msbit = 1 << 3;

const Metric = struct { left: i16, right: i16, advance: i16, ascent: i16, descent: i16 };

fn Reader(comptime data: []const u8) type {
    return struct {
        fn table(comptime kind: u32) []const u8 {
            const n = std.mem.readInt(u32, data[4..8], .little);
            for (0..n) |i| {
                const e = data[8 + 16 * i ..][0..16];
                if (std.mem.readInt(u32, e[0..4], .little) == kind) {
                    const size = std.mem.readInt(u32, e[8..12], .little);
                    const off = std.mem.readInt(u32, e[12..16], .little);
                    return data[off..][0..size];
                }
            }
            @compileError("PCF table missing");
        }
    };
}

fn int(comptime T: type, t: []const u8, off: usize, format: u32) T {
    const endian: std.builtin.Endian = if (format & f_msbyte != 0) .big else .little;
    return std.mem.readInt(T, t[off..][0..@sizeOf(T)], endian);
}

pub fn parse(comptime data: []const u8) Font {
    @setEvalBranchQuota(2_000_000);
    if (!std.mem.eql(u8, data[0..4], "\x01fcp")) @compileError("not a PCF file");
    const r = Reader(data);

    const acc = r.table(t_accelerators);
    const af = std.mem.readInt(u32, acc[0..4], .little);
    // format, 8 flag bytes, then font ascent and descent.
    const ascent: u8 = @intCast(int(i32, acc, 12, af));
    const descent: u8 = @intCast(int(i32, acc, 16, af));

    const met = r.table(t_metrics);
    const mf = std.mem.readInt(u32, met[0..4], .little);
    const compressed = mf & f_compressed_metrics != 0;
    const count: usize = if (compressed) int(u16, met, 4, mf) else int(u32, met, 4, mf);
    var metrics: [count]Metric = undefined;
    for (&metrics, 0..) |*m, i| {
        if (compressed) {
            const b = met[6 + 5 * i ..][0..5];
            m.* = .{
                .left = @as(i16, b[0]) - 0x80,
                .right = @as(i16, b[1]) - 0x80,
                .advance = @as(i16, b[2]) - 0x80,
                .ascent = @as(i16, b[3]) - 0x80,
                .descent = @as(i16, b[4]) - 0x80,
            };
        } else {
            const o = 8 + 12 * i;
            m.* = .{
                .left = int(i16, met, o, mf),
                .right = int(i16, met, o + 2, mf),
                .advance = int(i16, met, o + 4, mf),
                .ascent = int(i16, met, o + 6, mf),
                .descent = int(i16, met, o + 8, mf),
            };
        }
    }

    const bm = r.table(t_bitmaps);
    const bf = std.mem.readInt(u32, bm[0..4], .little);
    const pad: usize = @as(usize, 1) << @intCast(bf & 3);
    const bits_start = 8 + 4 * count + 16;
    const msbit = bf & f_msbit != 0;

    const enc = r.table(t_encodings);
    const ef = std.mem.readInt(u32, enc[0..4], .little);
    const min2: usize = @intCast(int(i16, enc, 4, ef));
    const max2: usize = @intCast(int(i16, enc, 6, ef));
    const min1: usize = @intCast(int(i16, enc, 8, ef));
    if (min1 != 0) @compileError("PCF font without a single-byte range");

    var font: Font = .{ .ascent = ascent, .descent = descent, .glyphs = undefined };
    for (&font.glyphs, first..) |*g, c| {
        if (c < min2 or c > max2) @compileError("PCF font lacks printable ASCII");
        const index = int(u16, enc, 14 + 2 * (c - min2), ef);
        if (index == 0xffff) @compileError("PCF font lacks a printable ASCII glyph");
        const m = metrics[index];
        const w: usize = @intCast(m.right - m.left);
        if (w > 32) @compileError("glyph wider than 32 pixels");
        const h: usize = @intCast(m.ascent + m.descent);
        const stride = (((w + 7) / 8) + pad - 1) / pad * pad;
        const off = bits_start + int(u32, bm, 8 + 4 * index, bf);
        var rows: [h]u32 = undefined;
        for (&rows, 0..) |*row, y| {
            row.* = 0;
            for (0..w) |x| {
                const byte = bm[off + y * stride + x / 8];
                const bit: u3 = @intCast(x % 8);
                const on = if (msbit) (byte >> (7 - bit)) & 1 else (byte >> bit) & 1;
                row.* |= @as(u32, on) << @intCast(x);
            }
        }
        const final = rows;
        const rects = toRects(h, rows);
        g.* = .{
            .advance = @intCast(m.advance),
            .left = @intCast(m.left),
            .ascent = @intCast(m.ascent),
            .rows = &final,
            .rects = rects,
        };
    }
    return font;
}

fn toRects(comptime h: usize, rows_in: [h]u32) []const Rect {
    var rows = rows_in;
    var out: [32 * 32]Rect = undefined;
    var n: usize = 0;
    for (0..h) |y| {
        while (rows[y] != 0) {
            const x0 = @ctz(rows[y]);
            const len = @ctz(~(rows[y] >> @intCast(x0)));
            const mask: u32 = (if (len == 32) ~@as(u32, 0) else (@as(u32, 1) << @intCast(len)) - 1) << @intCast(x0);
            // Grow down while the next row has exactly this run.
            var y1 = y + 1;
            while (y1 < h and rows[y1] & mask == mask and runAt(rows[y1], x0) == len) : (y1 += 1) {
                rows[y1] &= ~mask;
            }
            rows[y] &= ~mask;
            out[n] = .{ .x = x0, .y = y, .w = len, .h = y1 - y };
            n += 1;
        }
    }
    const final = out[0..n].*;
    return &final;
}

/// Length of the run starting at x0, or 0 if one starts earlier and covers it.
fn runAt(row: u32, x0: u5) u32 {
    if (x0 > 0 and (row >> (x0 - 1)) & 1 != 0) return 0;
    return @ctz(~(row >> x0));
}

test "ProFont parses" {
    const f = small;
    try std.testing.expect(f.lineHeight() > 8);
    const a = f.glyph('A');
    try std.testing.expect(a.advance > 3);
    try std.testing.expectEqual(f.glyph('M').advance, f.glyph('i').advance); // monospace
    var lit: u32 = 0;
    for (a.rows) |row| lit += @popCount(row);
    try std.testing.expect(lit > 8);
    var covered: u32 = 0;
    for (a.rects) |r| covered += @as(u32, r.w) * r.h;
    try std.testing.expectEqual(lit, covered);
    try std.testing.expectEqual(@as(usize, 0), blk: {
        var n: usize = 0;
        for (f.glyph(' ').rows) |row| n += @popCount(row);
        break :blk n;
    });
}
