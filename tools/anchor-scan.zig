//! anchor-scan: find the code and data that reference an address or a string.
//!
//!     anchor-scan [--depth N] <exe> <query>...
//!
//! A query is a virtual address (0x1579bcc80, e.g. an import slot) or text to
//! find in the exe's data sections. For text, a reference anywhere in the run
//! of printable bytes that ends at the match counts, because Rust packs string
//! literals end to end and a slice often starts before the part we searched for.
//!
//! Rust code rarely loads an anchor string directly. Panic and log sites point
//! at a static record (&str, line, column) and the code points at the record.
//! Data that points at a query is therefore followed for N more hops
//! (default 1) before scanning code.
//!
//! Output is TSV on stdout. Functions come from .pdata, so leaf functions,
//! which have no unwind info, show as "-".

const std = @import("std");
const pe = @import("pe.zig");

const usage =
    \\usage: anchor-scan [--depth N] <exe> <query>...
    \\  query: 0x<address> or text to search for in data sections
    \\
;

const Target = struct {
    /// Inclusive VA range a reference may point into.
    lo: u64,
    hi: u64,
    /// For text: the end of the match. A &str record only counts if its
    /// length field reaches this far, which rules out neighboring literals.
    need_end: ?u64,
    query: usize,
    /// The data record this target was reached through, if any.
    via: ?u64,
    /// Where the searched-for thing starts. Hits report their distance from it,
    /// so 0 means an exact reference and anything else a neighboring literal.
    anchor: u64,
};

const Hit = struct {
    query: usize,
    via: ?u64,
    site: u64,
    points_to: u64,
    anchor: u64,
    kind: []const u8,
    function: ?pe.RuntimeFunction,
};

/// Longest run of printable bytes we walk back over from a text match.
const max_run_back = 4096;

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);

    var depth: u32 = 1;
    var positional: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--depth") and i + 1 < args.len) {
            i += 1;
            depth = try std.fmt.parseInt(u32, args[i], 10);
        } else {
            try positional.append(gpa, args[i]);
        }
    }
    if (positional.items.len < 2) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    const exe_path = positional.items[0];
    const queries = positional.items[1..];

    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, exe_path, gpa, .unlimited);
    var img = try pe.Image.parse(gpa, bytes, false);
    defer img.deinit(gpa);

    var targets: std.ArrayList(Target) = .empty;
    for (queries, 0..) |q, qi| {
        if (parseAddress(q)) |va| {
            try targets.append(gpa, .{ .lo = va, .hi = va, .need_end = null, .query = qi, .via = null, .anchor = va });
        } else {
            const before = targets.items.len;
            try findText(gpa, img, q, qi, &targets);
            if (targets.items.len == before) std.debug.print("not found: {s}\n", .{q});
        }
    }

    var hits: std.ArrayList(Hit) = .empty;
    var seen_records: std.AutoHashMapUnmanaged(u64, void) = .empty;

    var frontier_start: usize = 0;
    var hop: u32 = 0;
    while (hop < depth) : (hop += 1) {
        const frontier_end = targets.items.len;
        if (frontier_start == frontier_end) break;
        const frontier = try gpa.dupe(Target, targets.items[frontier_start..frontier_end]);
        sortTargets(frontier);
        try scanData(gpa, img, frontier, &targets, &hits, &seen_records);
        frontier_start = frontier_end;
    }

    sortTargets(targets.items);
    try scanCode(gpa, img, targets.items, &hits);

    std.mem.sort(Hit, hits.items, {}, hitLessThan);

    var buf: [64 * 1024]u8 = undefined;
    var file_writer: std.Io.File.Writer = .init(.stdout(), io, &buf);
    const out = &file_writer.interface;
    try out.print("query\tvia\tsite\tkind\tpoints_to\tdelta\tfunction\n", .{});
    for (hits.items) |h| {
        try out.print("{s}\t", .{queries[h.query]});
        if (h.via) |v| try out.print("0x{x}\t", .{v}) else try out.print("-\t", .{});
        const delta = @as(i64, @bitCast(h.points_to -% h.anchor));
        try out.print("0x{x}\t{s}\t0x{x}\t{d}\t", .{ h.site, h.kind, h.points_to, delta });
        if (h.function) |f|
            try out.print("0x{x}-0x{x}\n", .{ img.rvaToVa(f.begin), img.rvaToVa(f.end) })
        else
            try out.print("-\n", .{});
    }
    try out.flush();
}

fn parseAddress(q: []const u8) ?u64 {
    if (!std.mem.startsWith(u8, q, "0x")) return null;
    return std.fmt.parseInt(u64, q[2..], 16) catch null;
}

fn findText(
    gpa: std.mem.Allocator,
    img: pe.Image,
    text: []const u8,
    query: usize,
    targets: *std.ArrayList(Target),
) !void {
    for (img.sections) |s| {
        if (s.isCode()) continue;
        const data = img.sectionBytes(s);
        const base = img.rvaToVa(s.rva);
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, data, from, text)) |m| : (from = m + 1) {
            var start = m;
            while (start > 0 and m - start < max_run_back and isPrintable(data[start - 1])) start -= 1;
            try targets.append(gpa, .{
                .lo = base + start,
                .hi = base + m,
                .need_end = base + m + text.len,
                .query = query,
                .via = null,
                .anchor = base + m,
            });
        }
    }
}

fn isPrintable(c: u8) bool {
    return c >= 0x20 and c < 0x7f;
}

/// Pointer-sized values in data sections that point into a target. Each one
/// becomes a new target, so the next hop or the code scan can find who uses it.
fn scanData(
    gpa: std.mem.Allocator,
    img: pe.Image,
    frontier: []const Target,
    targets: *std.ArrayList(Target),
    hits: *std.ArrayList(Hit),
    seen: *std.AutoHashMapUnmanaged(u64, void),
) !void {
    const span = maxSpan(frontier);
    for (img.sections) |s| {
        if (s.isCode()) continue;
        const data = img.sectionBytes(s);
        const base = img.rvaToVa(s.rva);
        var p: usize = 0;
        while (p + 8 <= data.len) : (p += 8) {
            const v = std.mem.readInt(u64, data[p..][0..8], .little);
            var it = matches(frontier, span, v);
            while (it.next()) |t| {
                if (t.need_end) |end| {
                    if (p + 16 > data.len) continue;
                    const len = std.mem.readInt(u64, data[p + 8 ..][0..8], .little);
                    if (len > 1 << 20 or v + len < end) continue;
                }
                const record = base + p;
                try hits.append(gpa, .{
                    .query = t.query,
                    .via = t.via,
                    .site = record,
                    .points_to = v,
                    .anchor = t.anchor,
                    .kind = "data",
                    .function = null,
                });
                const gop = try seen.getOrPut(gpa, record);
                if (!gop.found_existing) {
                    try targets.append(gpa, .{ .lo = record, .hi = record, .need_end = null, .query = t.query, .via = record, .anchor = record });
                }
            }
        }
    }
}

/// RIP-relative operands (ModRM mod=00 rm=101) and direct call/jmp rel32 whose
/// destination is a target. A stray 0xe8/0xe9 byte can produce a false hit, but
/// it also has to land exactly on a target, so these are rare.
/// Assumes the displacement is the last field of the instruction, which holds
/// for lea, mov, call and jmp. Instructions with an immediate after the
/// displacement (cmp [rip+x], imm) are missed.
fn scanCode(gpa: std.mem.Allocator, img: pe.Image, targets: []const Target, hits: *std.ArrayList(Hit)) !void {
    if (targets.len == 0) return;
    const span = maxSpan(targets);
    const min = targets[0].lo;
    var max: u64 = 0;
    for (targets) |t| max = @max(max, t.hi);

    for (img.sections) |s| {
        if (!s.isCode()) continue;
        const code = img.sectionBytes(s);
        const base = img.rvaToVa(s.rva);
        var p: usize = 2;
        while (p + 4 <= code.len) : (p += 1) {
            // RIP-relative ModRM, or a direct call/jmp rel32. Both end in the displacement.
            const op = code[p - 1];
            if (op & 0xc7 != 0x05 and op != 0xe8 and op != 0xe9) continue;
            const disp = std.mem.readInt(i32, code[p..][0..4], .little);
            const next_ip: i64 = @intCast(base + p + 4);
            const dest: u64 = @bitCast(next_ip + disp);
            if (dest < min or dest > max) continue;
            var it = matches(targets, span, dest);
            while (it.next()) |t| {
                const site_rva: u32 = @intCast(s.rva + p);
                try hits.append(gpa, .{
                    .query = t.query,
                    .via = t.via,
                    .site = base + p,
                    .points_to = dest,
                    .anchor = t.anchor,
                    .kind = instructionKind(code, p),
                    .function = img.functionAt(site_rva),
                });
            }
        }
    }
}

/// Guess the instruction from the bytes before the displacement. Only used
/// for display; "other" hits deserve a look in a disassembler.
fn instructionKind(code: []const u8, p: usize) []const u8 {
    const modrm = code[p - 1];
    if (modrm == 0xe8) return "call-rel";
    if (modrm == 0xe9) return "jmp-rel";
    return switch (code[p - 2]) {
        0x8d => "lea",
        0x8b => "load",
        0x89 => "store",
        0xff => switch ((modrm >> 3) & 7) {
            2 => "call",
            4 => "jmp",
            6 => "push",
            else => "other",
        },
        else => if (p >= 3 and code[p - 3] == 0x0f) "sse" else "other",
    };
}

fn sortTargets(ts: []Target) void {
    std.mem.sort(Target, ts, {}, struct {
        fn lessThan(_: void, a: Target, b: Target) bool {
            return a.lo < b.lo;
        }
    }.lessThan);
}

fn maxSpan(ts: []const Target) u64 {
    var span: u64 = 0;
    for (ts) |t| span = @max(span, t.hi - t.lo);
    return span;
}

/// Targets (sorted by lo) whose range contains v. Ranges can overlap when two
/// matches share a run of text, so this walks back up to `span` bytes.
fn matches(ts: []const Target, span: u64, v: u64) MatchIterator {
    var lo: usize = 0;
    var hi: usize = ts.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (ts[mid].lo <= v) lo = mid + 1 else hi = mid;
    }
    return .{ .ts = ts, .span = span, .v = v, .i = lo };
}

const MatchIterator = struct {
    ts: []const Target,
    span: u64,
    v: u64,
    i: usize,

    fn next(it: *MatchIterator) ?Target {
        while (it.i > 0) {
            it.i -= 1;
            const t = it.ts[it.i];
            if (it.v - t.lo > it.span) return null;
            if (it.v <= t.hi) return t;
        }
        return null;
    }
};

fn hitLessThan(_: void, a: Hit, b: Hit) bool {
    if (a.query != b.query) return a.query < b.query;
    return a.site < b.site;
}
