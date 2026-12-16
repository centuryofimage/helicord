//! cross-port: find a build file's functions in the same Discord version for
//! another platform.
//!
//!     cross-port <exe> <build.toml> <other exe> [--address 0x...]...
//!
//! port-build compares code, which only works on one platform. Here the two
//! exes come from the same source with the same compiler, so a function refers
//! to the same things in both: the places it can panic at (file, line and
//! column) and its strings. Functions that share what nobody else has are
//! pairs. From there it spreads along the calls: when a pair makes the same
//! number of calls between two that are known, those in between go together.
//!
//! Output is TSV: entry, address, address in the other exe, how sure (the share
//! of the votes it got, and how many), and what came second. Look at the code
//! before hooking any of it: a wrong pair looks like a right one here.
//! `--address` also lists the function's calls and callers with their pairs, to
//! find by hand what has none.

const std = @import("std");
const Binary = @import("binary.zig").Binary;

const usage =
    \\usage: cross-port <exe> <build.toml> <other exe> [--address 0x...]...
    \\
;

const none = std.math.maxInt(u32);

const Function = struct {
    va: u64,
    size: u64 = 0,
    /// Hashes of what it refers to, and the functions it calls in the order of
    /// the code.
    facts: std.ArrayList(u64) = .empty,
    calls: std.ArrayList(u32) = .empty,
    /// Its other half in the other exe.
    pair: u32 = none,
    votes: f32 = 0,
    share: f32 = 0,
    second: u32 = none,
};

const Exe = struct {
    bin: Binary,
    functions: []Function,
    index: std.AutoHashMapUnmanaged(u64, u32),

    fn at(e: Exe, va: u64) ?u32 {
        return e.index.get(va);
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 4) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    var a = try load(gpa, try cwd.readFileAlloc(io, args[1], gpa, .unlimited));
    var b = try load(gpa, try cwd.readFileAlloc(io, args[3], gpa, .unlimited));

    var count = try pairByFacts(gpa, &a, &b);
    std.debug.print("{d} and {d} functions, {d} pairs by what they refer to\n", .{ a.functions.len, b.functions.len, count });
    for (0..12) |_| {
        const more = try pairByCalls(gpa, &a, &b);
        count += more;
        std.debug.print("{d} more by calls\n", .{more});
        if (more < 20) break;
    }

    var buf: [4096]u8 = undefined;
    var file_writer: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &file_writer.interface;
    const text = try cwd.readFileAlloc(io, args[2], gpa, .unlimited);
    var table: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len > 2 and line[0] == '[') {
            table = line[1 .. std.mem.indexOfScalar(u8, line, ']') orelse continue];
        } else if (std.mem.startsWith(u8, line, "va = ")) {
            const va = std.fmt.parseInt(u64, std.mem.sliceTo(line[5..], ' '), 0) catch continue;
            try report(out, a, b, table, va);
        }
    }
    var i: usize = 4;
    while (i + 1 < args.len) : (i += 2) {
        const va = try std.fmt.parseInt(u64, args[i + 1], 0);
        try report(out, a, b, "-", va);
        try neighbors(out, a, b, va);
    }
    try out.flush();
}

fn report(out: *std.Io.Writer, a: Exe, b: Exe, name: []const u8, va: u64) !void {
    try out.print("{s}\t0x{x}\t", .{ name, va });
    const f = a.functions[a.at(va) orelse return out.writeAll("not a function\n")];
    if (f.pair == none) return out.print("none\t{d} facts, {d} calls\n", .{ f.facts.items.len, f.calls.items.len });
    const g = b.functions[f.pair];
    try out.print("0x{x}\t{d:.0}% of {d:.1}", .{ g.va, f.share * 100, f.votes });
    if (f.second != none) try out.print("\tthen 0x{x}", .{b.functions[f.second].va});
    try out.print("\tsize {d} and {d}\n", .{ f.size, g.size });
}

fn neighbors(out: *std.Io.Writer, a: Exe, b: Exe, va: u64) !void {
    const me = a.at(va) orelse return;
    for (a.functions[me].calls.items) |callee| try pairLine(out, a, b, "calls", callee);
    var left: u32 = 20;
    for (a.functions, 0..) |f, i| if (std.mem.indexOfScalar(u32, f.calls.items, me) != null) {
        try pairLine(out, a, b, "called by", @intCast(i));
        left -= 1;
        if (left == 0) return;
    };
}

fn pairLine(out: *std.Io.Writer, a: Exe, b: Exe, what: []const u8, i: u32) !void {
    const f = a.functions[i];
    try out.print("  {s}\t0x{x}\t", .{ what, f.va });
    if (f.pair == none) try out.writeAll("none\n") else try out.print("0x{x}\n", .{b.functions[f.pair].va});
}

fn load(gpa: std.mem.Allocator, bytes: []u8) !Exe {
    const bin = try Binary.parse(gpa, bytes);
    var e: Exe = .{ .bin = bin, .functions = &.{}, .index = .empty };
    var functions: std.ArrayList(Function) = .empty;
    for (bin.pieces) |p| {
        const gop = try e.index.getOrPut(gpa, p.function);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(functions.items.len);
            try functions.append(gpa, .{ .va = p.function });
        }
        functions.items[gop.value_ptr.*].size += p.end - p.begin;
    }

    for (bin.sections) |s| if (s.code) {
        var p: usize = 3;
        while (p + 4 <= s.bytes.len) : (p += 1) {
            const lea = s.bytes[p - 2] == 0x8d and s.bytes[p - 1] & 0xc7 == 0x05 and s.bytes[p - 3] & 0xf8 == 0x48;
            const branch = if (lea) null else bin.branchAt(s, p);
            if (!lea and branch == null) continue;
            const piece = bin.pieceAt(s.va + p) orelse continue;
            const me = e.index.get(piece.function).?;
            if (branch) |br| {
                const callee = e.index.get(br.dest) orelse new: {
                    // Windows doesn't list functions that need no unwinding.
                    if (!br.call or bin.pieceAt(br.dest) != null or !bin.isCode(br.dest)) continue;
                    try e.index.put(gpa, br.dest, @intCast(functions.items.len));
                    try functions.append(gpa, .{ .va = br.dest });
                    break :new @as(u32, @intCast(functions.items.len - 1));
                };
                if (br.dest != piece.function) try functions.items[me].calls.append(gpa, callee);
                continue;
            }
            const disp = std.mem.readInt(i32, s.bytes[p..][0..4], .little);
            const dest = (s.va + p + 4) +% @as(u64, @bitCast(@as(i64, disp)));
            const f = &functions.items[me];
            if (factAt(bin, dest)) |h| if (std.mem.indexOfScalar(u64, f.facts.items, h) == null) try f.facts.append(gpa, h);
        }
    };
    e.functions = functions.items;
    return e;
}

/// A hash of what's at a data address: a panic location, a string, or the
/// first bytes of text.
fn factAt(bin: Binary, va: u64) ?u64 {
    if (bin.isCode(va)) return null;
    if (bin.bytesAt(va, 24)) |r| {
        const ptr = std.mem.readInt(u64, r[0..8], .little);
        const len = std.mem.readInt(u64, r[8..16], .little);
        if (len > 3 and len < 400) if (bin.bytesAt(ptr, len)) |s| if (isText(s)) {
            var h: std.hash.Wyhash = .init(0);
            if (std.mem.endsWith(u8, s, ".rs")) {
                // Each system has its own build folder and slashes.
                var parts = std.mem.splitBackwardsAny(u8, s, "/\\");
                for (0..3) |_| h.update(parts.next() orelse break);
                h.update(r[16..24]); // line and column
            } else h.update(s);
            return h.final();
        };
    }
    const s = bin.bytesAt(va, 10) orelse return null;
    return if (isText(s)) std.hash.Wyhash.hash(1, s) else null;
}

fn isText(s: []const u8) bool {
    for (s) |ch| if (ch < 0x20 and ch != '\n' and ch != '\t' or ch == 0x7f) return false;
    return true;
}

const Votes = std.AutoArrayHashMapUnmanaged(u32, f32);

/// Rare facts count most. One that many functions have says nothing.
fn pairByFacts(gpa: std.mem.Allocator, a: *Exe, b: *Exe) !u32 {
    const List = std.ArrayList(u32);
    var users: [2]std.AutoHashMapUnmanaged(u64, List) = .{ .empty, .empty };
    for (&users, [_]*Exe{ a, b }) |*u, e| for (e.functions, 0..) |f, i| for (f.facts.items) |h| {
        const gop = try u.getOrPut(gpa, h);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(gpa, @intCast(i));
    };
    const votes = try gpa.alloc(Votes, a.functions.len);
    @memset(votes, .empty);
    for (a.functions, votes) |f, *v| for (f.facts.items) |h| {
        const there = users[1].get(h) orelse continue;
        const here = users[0].get(h).?;
        if (there.items.len > 40 or here.items.len > 40) continue;
        const w = 1 / @as(f32, @floatFromInt(here.items.len * there.items.len));
        for (there.items) |g| (try v.getOrPutValue(gpa, g, 0)).value_ptr.* += w;
    };
    return settle(gpa, a, b, votes, 0.2);
}

/// The calls of pairs, lined up.
fn pairByCalls(gpa: std.mem.Allocator, a: *Exe, b: *Exe) !u32 {
    const votes = try gpa.alloc(Votes, a.functions.len);
    @memset(votes, .empty);
    for (a.functions) |f| {
        if (f.pair == none) continue;
        const xs = f.calls.items;
        const ys = b.functions[f.pair].calls.items;
        var i: usize = 0;
        var j: usize = 0;
        while (i < xs.len or j < ys.len) {
            // Up to the next call that both have.
            var ni = i;
            var nj = j;
            const anchor = while (ni < xs.len) : (ni += 1) {
                const p = a.functions[xs[ni]].pair;
                if (p == none) continue;
                if (std.mem.indexOfScalarPos(u32, ys, j, p)) |at| if (at - j <= ni - i + 3) {
                    nj = at;
                    break true;
                };
            } else false;
            if (!anchor) {
                ni = xs.len;
                nj = ys.len;
            }
            const n = ni - i;
            if (n == nj - j and n > 0) {
                const w = 1 / @as(f32, @floatFromInt(if (anchor and i > 0) @max(1, n / 2) else n));
                for (xs[i..ni], ys[j..nj]) |x, y| {
                    if (a.functions[x].pair != none or b.functions[y].pair != none) continue;
                    (try votes[x].getOrPutValue(gpa, y, 0)).value_ptr.* += w;
                }
            }
            i = ni + 1;
            j = nj + 1;
        }
    }
    return settle(gpa, a, b, votes, 0.45);
}

/// Pair those that chose each other, clearly.
fn settle(gpa: std.mem.Allocator, a: *Exe, b: *Exe, votes: []Votes, least: f32) !u32 {
    const Best = struct { by: u32 = none, votes: f32 = 0, tied: bool = false };
    const back = try gpa.alloc(Best, b.functions.len);
    @memset(back, .{});
    for (votes, 0..) |v, x| for (v.keys(), v.values()) |y, w| {
        const best = &back[y];
        if (w > best.votes) best.* = .{ .by = @intCast(x), .votes = w } else if (w == best.votes) best.tied = true;
    };
    var count: u32 = 0;
    for (votes, 0..) |v, x| {
        const f = &a.functions[x];
        if (f.pair != none) continue;
        var first: u32 = none;
        var second: u32 = none;
        var most: f32 = 0;
        var next: f32 = 0;
        var all: f32 = 0;
        for (v.keys(), v.values()) |y, w| {
            all += w;
            if (w > most) {
                second = first;
                next = most;
                first = y;
                most = w;
            } else if (w > next) {
                second = y;
                next = w;
            }
        }
        if (first == none or most < least or most < next * 1.5) continue;
        if (back[first].by != x or back[first].tied or b.functions[first].pair != none) continue;
        const g = &b.functions[first];
        // The same source makes code of about the same length.
        if (f.size > 0 and g.size > 0 and (f.size > g.size * 3 + 64 or g.size > f.size * 3 + 64)) continue;
        f.pair = first;
        f.votes = all;
        f.share = most / all;
        f.second = second;
        g.pair = @intCast(x);
        count += 1;
    }
    return count;
}
