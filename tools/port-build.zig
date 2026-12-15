//! port-build: carry a build file's addresses over to another build of
//! Discord for the same platform.
//!
//!     port-build <old exe> <old build.toml> <new exe> [<version> <new build.toml>]
//!
//! With the last two it also writes the new build file, without the addresses
//! it wasn't sure of: `zig build` then names the ones the core still needs.
//! See docs/new-build.md.
//!
//! Most functions compile to nearly the same bytes from one build to the next;
//! only the addresses in them move. So, for each entry with a `va`:
//!
//!     size   the function of the same size with the most equal bytes
//!     runs   for one that changed size: the function sharing the most 8-byte
//!            runs with it
//!     refs   functions that refer to the entry, matched by size, say where
//!            it went: each votes with what it refers to at the same place
//!
//! find-fn is the other half: it needs `find` lines but works across platforms
//! and through larger changes.
//!
//! Output is TSV: entry, verdict, old address, new address, then each method's
//! answer. The verdict is `sure` when a method is clear and none disagrees,
//! `check` when there's an answer but not a clear one, `none` otherwise.
//! An entry with a `value` (a struct offset) can't be looked up, only checked:
//! the second table says what number now sits where the old one was, over all
//! functions that still match. Different structs share offsets, so a split vote
//! isn't necessarily a move.
//!
//! `constants` are the numbers that differ in a same-size match apart from
//! addresses, old>new: a struct field that moved shows up there.

const std = @import("std");
const Binary = @import("binary.zig").Binary;
const build_id = @import("build_id");

const usage =
    \\usage: port-build <old exe> <old build.toml> <new exe> [<version> <new build.toml>]
    \\
;

const Entry = struct { name: []const u8, va: u64 };
const Lists = struct { addresses: []Entry, values: []Entry };
const Match = struct { va: u64, score: f32, second: f32 = 0 };

/// Below this a same-size match isn't one. Right ones score 0.8 to 1, the
/// next best around 0.1 to 0.3.
const good = 0.7;

const Build = struct {
    bin: Binary,
    /// Indices into bin.pieces, sorted by size.
    by_size: []u32,

    fn load(gpa: std.mem.Allocator, bytes: []u8) !Build {
        const bin = try Binary.parse(gpa, bytes);
        const order = try gpa.alloc(u32, bin.pieces.len);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, order, bin, struct {
            fn lessThan(b: Binary, x: u32, y: u32) bool {
                return size(b, x) < size(b, y);
            }
        }.lessThan);
        return .{ .bin = bin, .by_size = order };
    }

    fn size(b: Binary, i: u32) u64 {
        return b.pieces[i].end - b.pieces[i].begin;
    }

    fn bytesAt(b: Build, va: u64, len: u64) ?[]const u8 {
        for (b.bin.sections) |s| {
            if (va < s.va or va + len > s.va + s.bytes.len) continue;
            return s.bytes[@intCast(va - s.va)..][0..@intCast(len)];
        }
        return null;
    }

    fn inImage(b: Build, va: u64) bool {
        for (b.bin.sections) |s| if (va >= s.va and va < s.va + s.bytes.len) return true;
        return false;
    }

    /// The piece of the same size whose bytes are most like `code`.
    fn mostLike(b: Build, code: []const u8) ?Match {
        var lo: usize = 0;
        var hi: usize = b.by_size.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (size(b.bin, b.by_size[mid]) < code.len) lo = mid + 1 else hi = mid;
        }
        var best: Match = .{ .va = 0, .score = 0 };
        for (b.by_size[lo..]) |i| {
            if (size(b.bin, i) != code.len) break;
            const other = b.bytesAt(b.bin.pieces[i].begin, code.len) orelse continue;
            var equal: usize = 0;
            for (code, other) |x, y| equal += @intFromBool(x == y);
            const score = @as(f32, @floatFromInt(equal)) / @as(f32, @floatFromInt(code.len));
            if (score > best.score) {
                // Read before the assignment, which writes field by field.
                const second = best.score;
                best = .{ .va = b.bin.pieces[i].begin, .score = score, .second = second };
            } else best.second = @max(best.second, score);
        }
        return if (best.va == 0) null else best;
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len != 4 and args.len != 6) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const old = try Build.load(gpa, try cwd.readFileAlloc(io, args[1], gpa, .unlimited));
    const old_text = try cwd.readFileAlloc(io, args[2], gpa, .unlimited);
    const lists = try parseEntries(gpa, old_text);
    const entries = lists.addresses;
    const new_bytes = try cwd.readFileAlloc(io, args[3], gpa, .unlimited);
    const new = try Build.load(gpa, new_bytes);
    const sure = try gpa.alloc(?u64, entries.len);

    const by_size = try gpa.alloc(?Match, entries.len);
    for (entries, by_size) |e, *m| {
        const code = functionCode(old, e.va);
        m.* = if (code) |c| new.mostLike(c) else null;
    }
    const by_runs = try matchRuns(gpa, old, new, entries, by_size);
    const by_refs = try matchRefs(gpa, old, new, entries);

    var buf: [16 * 1024]u8 = undefined;
    var file_writer: std.Io.File.Writer = .init(.stdout(), io, &buf);
    const out = &file_writer.interface;
    try out.print("entry\tverdict\told\tnew\tsize\truns\trefs\tconstants\n", .{});
    for (entries, by_size, by_runs, by_refs, sure) |e, size, runs, refs, *s| {
        var answer: ?u64 = null;
        var clear = false;
        var disagree = false;
        if (size) |m| if (m.score >= good) {
            answer = m.va;
            clear = m.score - m.second > 0.3;
        };
        if (runs) |m| if (m.score >= 0.3) {
            if (answer) |a| disagree = disagree or (clear and a != m.va) else {
                answer = m.va;
                clear = m.score > 2 * m.second;
            }
        };
        if (refs) |r| if (r.votes > 0) {
            const strong = r.votes * 4 >= r.of * 3;
            if (answer == r.va) {
                clear = clear or strong;
            } else if (answer == null or !clear) {
                // A weak match by bytes loses to what callers say.
                answer = r.va;
                clear = strong and r.of >= 2;
            } else if (strong) disagree = true;
        };
        const verdict = if (answer == null) "none" else if (clear and !disagree) "sure" else "check";
        s.* = if (clear and !disagree) answer else null;
        try out.print("{s}\t{s}\t0x{x}\t", .{ e.name, verdict, e.va });
        if (answer) |a| try out.print("0x{x}", .{a}) else try out.print("-", .{});
        for ([_]?Match{ size, runs }) |found| {
            if (found) |m| try out.print("\t0x{x} {d:.2}/{d:.2}", .{ m.va, m.score, m.second }) else try out.print("\t-", .{});
        }
        if (refs) |r| try out.print("\t0x{x} {d}/{d}\t", .{ r.va, r.votes, r.of }) else try out.print("\t-\t", .{});
        if (size) |m| if (m.score >= good and answer == m.va) try printConstants(old, new, e.va, m.va, out);
        try out.print("\n", .{});
    }
    try printValues(gpa, old, new, lists.values, out);
    try out.flush();
    if (args.len == 6) {
        var file = try cwd.createFile(io, args[5], .{ .exclusive = true }); // never over one with fixes by hand
        defer file.close(io);
        var file_buf: [4096]u8 = undefined;
        var w: std.Io.File.Writer = .init(file, io, &file_buf);
        try writeBuild(&w.interface, old, old_text, entries, sure, new_bytes, args[4]);
        try w.interface.flush();
    }
}

fn value(line: []const u8) ?u64 {
    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return null;
    const end = std.mem.indexOfScalar(u8, line, '#') orelse line.len;
    return std.fmt.parseInt(u64, std.mem.trim(u8, line[eq + 1 .. end], " "), 0) catch null;
}

fn writeBuild(w: *std.Io.Writer, old: Build, old_text: []const u8, entries: []const Entry, sure: []const ?u64, exe: []const u8, version: []const u8) !void {
    const id = build_id.fromHeaders(exe[0..4096]) orelse return error.NotPe;
    const old_version = blk: {
        const key = "\nversion = \"";
        const at = (std.mem.indexOf(u8, old_text, key) orelse return error.BadLine) + key.len;
        break :blk old_text[at .. std.mem.indexOfScalarPos(u8, old_text, at, '"') orelse return error.BadLine];
    };
    try w.print(
        \\# Addresses for Discord Phoenix {s}, carried over from {s}.toml by
        \\# tools/port-build.zig. What each entry is and how to find it is there.
        \\
        \\[build]
        \\version = "{s}"
        \\pe_hash = 0x{x}
        \\pe_checksum = 0x{x}
        \\size_of_image = 0x{x}
        \\
    , .{ version, old_version, version, id.pe_hash, id.pe_checksum, id.size_of_image });
    var lines = std.mem.splitScalar(u8, old_text, '\n');
    var table: []const u8 = "";
    var pending = false;
    var n: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            table = line;
            pending = true;
            continue;
        }
        if (std.mem.eql(u8, table, "[build]")) continue;
        // Descriptions stay in the old file, and so do `find` lines: one place to fix them.
        for ([_][]const u8{ "how", "kind", "find" }) |key| {
            if (std.mem.startsWith(u8, line, key) and std.mem.startsWith(u8, std.mem.trimStart(u8, line[key.len..], " "), "=")) break;
        } else {
            const is_va = std.mem.startsWith(u8, line, "va = ");
            if (is_va) {
                defer n += 1;
                if (sure[n] == null) {
                    // Its other lines describe the address.
                    table = "";
                    pending = false;
                    try w.print("\n# not found: {s}\n", .{entries[n].name});
                    continue;
                }
            }
            if (table.len == 0) continue;
            // Addresses noted under other names weren't looked for.
            if (!is_va) if (value(line)) |v| if (old.inImage(v)) continue;
            if (pending) try w.print("\n{s}\n", .{table});
            pending = false;
            if (is_va) try w.print("va = 0x{x}\n", .{sure[n - 1].?}) else try w.print("{s}\n", .{line});
        }
    }
}

fn functionCode(b: Build, va: u64) ?[]const u8 {
    const p = b.bin.pieceAt(va) orelse return null;
    if (p.begin != va) return null;
    return b.bytesAt(va, p.end - va);
}

/// Where the operand ending at `p + 4` points, if the bytes before it look
/// like a rip-relative operand or a direct call or jump.
fn reference(code: []const u8, va: u64, p: usize) ?u64 {
    if (p < 1 or p + 4 > code.len) return null;
    const op = code[p - 1];
    if (op & 0xc7 != 0x05 and op != 0xe8 and op != 0xe9) return null;
    const disp = std.mem.readInt(i32, code[p..][0..4], .little);
    return (va + p + 4) +% @as(u64, @bitCast(@as(i64, disp)));
}

/// Numbers that differ between two functions of the same size, other than
/// references into the image.
fn printConstants(old: Build, new: Build, old_va: u64, new_va: u64, out: *std.Io.Writer) !void {
    const a = functionCode(old, old_va) orelse return;
    const b = new.bytesAt(new_va, a.len) orelse return;
    var seen: [64]u64 = undefined;
    var count: usize = 0;
    var i: usize = 0;
    outer: while (i < a.len) : (i += 1) {
        if (a[i] == b[i]) continue;
        // The reference this byte is part of, if any.
        for (0..4) |back| {
            if (i < back) break;
            const x = reference(a, old_va, i - back) orelse continue;
            const y = reference(b, new_va, i - back) orelse continue;
            if (old.inImage(x) and new.inImage(y)) {
                i = i - back + 3;
                continue :outer;
            }
        }
        if (i + 4 > a.len) return;
        const x = std.mem.readInt(u32, a[i..][0..4], .little);
        const y = std.mem.readInt(u32, b[i..][0..4], .little);
        const pair = @as(u64, x) << 32 | y;
        // The lowest bytes of a number can be equal, so show the place too.
        const known = std.mem.indexOfScalar(u64, seen[0..count], pair) != null;
        if (!known) {
            if (count == seen.len) return;
            seen[count] = pair;
            count += 1;
            try out.print("{s}+0x{x}:{x}>{x}", .{ if (count > 1) " " else "", i, x, y });
        }
        i += 3;
    }
}

/// For functions without a good match of the same size: the function in the
/// new build that has the most of its 8-byte runs.
fn matchRuns(gpa: std.mem.Allocator, old: Build, new: Build, entries: []const Entry, by_size: []const ?Match) ![]?Match {
    const result = try gpa.alloc(?Match, entries.len);
    @memset(result, null);
    const Use = struct { entry: u32, next: u32 };
    const none = std.math.maxInt(u32);
    var uses: std.ArrayList(Use) = .empty;
    var runs: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    const totals = try gpa.alloc(u32, entries.len);
    @memset(totals, 0);
    for (entries, by_size, 0..) |e, m, n| {
        if (m) |x| if (x.score >= good) continue;
        const code = functionCode(old, e.va) orelse continue;
        if (code.len < 64) continue;
        var p: usize = 0;
        next: while (p + 8 <= code.len) : (p += 1) {
            // Not ones with an address in them: those differ in every build.
            for (0..12) |d| if (p + 8 > d + 1) {
                const at = p + 8 - d - 1;
                if (reference(code, e.va, at)) |r| if (old.inImage(r)) continue :next;
            };
            const run = std.mem.readInt(u64, code[p..][0..8], .little);
            const gop = try runs.getOrPut(gpa, run);
            if (gop.found_existing and uses.items[gop.value_ptr.*].entry == n) continue;
            try uses.append(gpa, .{ .entry = @intCast(n), .next = if (gop.found_existing) gop.value_ptr.* else none });
            gop.value_ptr.* = @intCast(uses.items.len - 1);
            totals[n] += 1;
        }
    }
    if (runs.count() == 0) return result;

    // Most positions aren't in the table; this rules them out cheaply.
    const filter = try gpa.alloc(bool, 1 << 22);
    @memset(filter, false);
    var keys = runs.keyIterator();
    while (keys.next()) |k| filter[slot(k.*)] = true;

    const Seen = struct { entry: u32, run: u64 };
    var seen: std.AutoHashMapUnmanaged(Seen, void) = .empty;
    const counts = try gpa.alloc(u32, entries.len);
    var function: usize = 0;
    while (function < new.bin.pieces.len) : (function += 1) {
        const piece = new.bin.pieces[function];
        const len = piece.end - piece.begin;
        if (len < 64) continue;
        const code = new.bytesAt(piece.begin, len) orelse continue;
        seen.clearRetainingCapacity();
        @memset(counts, 0);
        for (0..code.len - 7) |p| {
            const run = std.mem.readInt(u64, code[p..][0..8], .little);
            if (!filter[slot(run)]) continue;
            var use = runs.get(run) orelse continue;
            while (use != none) : (use = uses.items[use].next) {
                const entry = uses.items[use].entry;
                if ((try seen.getOrPut(gpa, .{ .entry = entry, .run = run })).found_existing) continue;
                counts[entry] += 1;
            }
        }
        if (seen.count() == 0) continue;
        for (counts, totals, result) |c, total, *r| {
            if (c == 0) continue;
            // Of both functions, or a huge one would have a bit of everything.
            const score = 2 * @as(f32, @floatFromInt(c)) / @as(f32, @floatFromInt(total + @max(total, len / 2)));
            if (r.*) |*best| {
                if (score > best.score) {
                    const second = best.score;
                    best.* = .{ .va = piece.begin, .score = score, .second = second };
                } else best.second = @max(best.second, score);
            } else r.* = .{ .va = piece.begin, .score = score };
        }
    }
    return result;
}

fn slot(run: u64) usize {
    return @intCast((run *% 0x9e3779b97f4a7c15) >> 42);
}

const Votes = struct { va: u64, votes: u32, of: u32 };

/// Where functions that refer to each entry refer to now.
fn matchRefs(gpa: std.mem.Allocator, old: Build, new: Build, entries: []const Entry) ![]?Votes {
    const max_sites = 48;
    const result = try gpa.alloc(?Votes, entries.len);
    @memset(result, null);
    var wanted: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    var low: u64 = std.math.maxInt(u64);
    var high: u64 = 0;
    for (entries, 0..) |e, n| {
        try wanted.put(gpa, e.va, @intCast(n));
        low = @min(low, e.va);
        high = @max(high, e.va);
    }
    const tallies = try gpa.alloc(std.AutoArrayHashMapUnmanaged(u64, u32), entries.len);
    @memset(tallies, .empty);
    const of = try gpa.alloc(u32, entries.len);
    @memset(of, 0);

    for (old.bin.sections) |s| if (s.code) {
        var p: usize = 1;
        while (p + 4 <= s.bytes.len) : (p += 1) {
            const dest = reference(s.bytes, s.va, p) orelse continue;
            if (dest < low or dest > high) continue;
            const n = wanted.get(dest) orelse continue;
            if (of[n] >= max_sites) continue;
            const piece = old.bin.pieceAt(s.va + p) orelse continue;
            const code = old.bytesAt(piece.begin, piece.end - piece.begin) orelse continue;
            if (code.len < 32) continue; // too little to tell apart
            const m = new.mostLike(code) orelse continue;
            // Copies of one generic function can tie; they refer to different things.
            if (m.score < good or m.score - m.second < 0.1) continue;
            const at: usize = @intCast(s.va + p - piece.begin);
            const there = reference(new.bytesAt(m.va, code.len) orelse continue, m.va, at) orelse continue;
            if (!new.inImage(there)) continue;
            of[n] += 1;
            const gop = try tallies[n].getOrPutValue(gpa, there, 0);
            gop.value_ptr.* += 1;
        }
    };
    for (tallies, of, result) |t, total, *r| {
        var it = t.iterator();
        while (it.next()) |x| if (r.* == null or x.value_ptr.* > r.*.?.votes) {
            r.* = .{ .va = x.key_ptr.*, .votes = x.value_ptr.*, .of = total };
        };
    }
    return result;
}

/// Offsets under this are in every second function; a vote says nothing.
const least_value = 0x200;

fn printValues(gpa: std.mem.Allocator, old: Build, new: Build, values: []const Entry, out: *std.Io.Writer) !void {
    const Tally = std.AutoArrayHashMapUnmanaged(u32, u32);
    var tallies: std.AutoHashMapUnmanaged(u32, Tally) = .empty;
    for (values) |v| if (v.va >= least_value and v.va < 1 << 31) try tallies.put(gpa, @intCast(v.va), .empty);
    const max_matches = 400;
    for (old.bin.sections) |s| if (s.code) {
        var p: usize = 2;
        while (p + 4 <= s.bytes.len) : (p += 1) {
            if (s.bytes[p + 2] != 0 or s.bytes[p + 3] != 0) continue;
            const tally = tallies.getPtr(std.mem.readInt(u32, s.bytes[p..][0..4], .little)) orelse continue;
            // A 32-bit displacement: ModRM mod 2, maybe with a SIB byte after it.
            // Not off rbp or rsp: those are places in the function's own frame.
            const direct = s.bytes[p - 1] & 0xc0 == 0x80 and s.bytes[p - 1] & 7 != 4 and s.bytes[p - 1] & 7 != 5;
            const sib = s.bytes[p - 2] & 0xc7 == 0x84 and s.bytes[p - 1] & 7 != 4 and s.bytes[p - 1] & 7 != 5;
            if (!direct and !sib) continue;
            var total: u32 = 0;
            for (tally.values()) |n| total += n;
            if (total >= max_matches) continue;
            const piece = old.bin.pieceAt(s.va + p) orelse continue;
            const code = old.bytesAt(piece.begin, piece.end - piece.begin) orelse continue;
            if (code.len < 32) continue;
            const m = new.mostLike(code) orelse continue;
            if (m.score < good or m.score - m.second < 0.1) continue;
            const there = new.bytesAt(m.va, code.len) orelse continue;
            const at: usize = @intCast(s.va + p - piece.begin);
            if (at < 2 or at + 4 > there.len or code[at - 1] != there[at - 1]) continue;
            const gop = try tally.getOrPutValue(gpa, std.mem.readInt(u32, there[at..][0..4], .little), 0);
            gop.value_ptr.* += 1;
        }
    };
    try out.print("\nvalue\told\tnow (votes)\n", .{});
    for (values) |v| {
        try out.print("{s}\t0x{x}\t", .{ v.name, v.va });
        const tally = tallies.get(std.math.cast(u32, v.va) orelse 0) orelse {
            try out.print("too common to check\n", .{});
            continue;
        };
        var t = tally;
        t.sort(struct {
            votes: []const u32,
            pub fn lessThan(c: @This(), a: usize, b: usize) bool {
                return c.votes[a] > c.votes[b];
            }
        }{ .votes = t.values() });
        for (t.keys()[0..@min(t.count(), 6)], t.values()[0..@min(t.count(), 6)]) |k, n| try out.print("0x{x} ({d})  ", .{ k, n });
        try out.print("\n", .{});
    }
}

fn parseEntries(gpa: std.mem.Allocator, text: []const u8) !Lists {
    var out: std.ArrayList(Entry) = .empty;
    var values: std.ArrayList(Entry) = .empty;
    var name: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len > 2 and line[0] == '[') name = line[1 .. std.mem.indexOfScalar(u8, line, ']') orelse return error.BadLine];
        const list = if (std.mem.startsWith(u8, line, "va = ")) &out else if (std.mem.startsWith(u8, line, "value = ")) &values else continue;
        var number = std.mem.trim(u8, line[std.mem.indexOfScalar(u8, line, '=').? + 1 ..], " ");
        number = number[0 .. std.mem.indexOfAny(u8, number, " #") orelse number.len];
        try list.append(gpa, .{ .name = name, .va = try std.fmt.parseInt(u64, number, 0) });
    }
    return .{ .addresses = out.items, .values = values.items };
}
