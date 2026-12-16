//! find-fn: find the functions in core/entries.toml by what they are rather than
//! where they are, in any build's executable.
//!
//!     find-fn <exe> <entries.toml> [entry...]
//!
//! An entry with a `find` line says what its function looks like: facts joined
//! by ` & ` that only one function satisfies together. Like the `find` strings
//! in Vencord's patches. They hold across builds and platforms because they
//! come from Discord's source, not from the compiler:
//!
//!     file:ops/typing.rs     can panic in this source file (end of the path,
//!                            with / on every platform)
//!     text:silentPrefix      uses exactly this string
//!     calls:client.send      calls that entry's function
//!     calledby:client.send   is called by it
//!     call:3/9 client.send   is what the 3rd of its 9 calls calls, in
//!                            code order. If it has more or fewer than 9, it
//!                            changed and nothing is found, so this only
//!                            lasts for small functions
//!     thunk:find.party_page  is nothing but a jump to it
//!     record:SOME_TEXT-0x8   isn't a function but data: 8 bytes before the
//!                            (pointer, length) of exactly this string
//!     literal:some text-0xf  isn't a function but text: 0xf bytes before the
//!                            only place in data that has this
//!     usedby:find.sidebar-0x200  that function refers to it, or to
//!                            something up to 0x200 bytes before it: the start
//!                            of the table it's in
//!     bytes:0x30             has a (pointer, length) of a short list of small
//!                            numbers at +0x30
//!     callers:2              is called or jumped to from that many places
//!     size:0x60              is a function shorter than this
//!     !file:ops/outbox.rs    the opposite of any of these
//!
//! `usedby`, `bytes`, `callers` and `size` only narrow down what the other facts found.
//!
//! An entry may exist only to be named by others (`[find.<name>]`, no `va`).
//! Output is TSV: entry, what came of it (same, moved, new, none, several),
//! the address found, the address in the file. Exits with 1 if any entry
//! with a `find` didn't give exactly one function.

const std = @import("std");
const Binary = @import("binary.zig").Binary;

const usage =
    \\usage: find-fn <exe> <entries.toml> [entry...]
    \\
;

const Kind = enum {
    file,
    text,
    calls,
    calledby,
    call,
    thunk,
    record,
    literal,
    usedby,
    bytes,
    callers,
    size,

    /// Whether `what` is another entry's name.
    fn named(k: Kind) bool {
        return switch (k) {
            .calls, .calledby, .call, .thunk, .usedby => true,
            .file, .text, .record, .literal, .bytes, .callers, .size => false,
        };
    }

    /// Whether it only narrows down what other facts found.
    fn narrows(k: Kind) bool {
        return k == .usedby or k == .bytes or k == .callers or k == .size;
    }
};
const Fact = struct {
    kind: Kind,
    what: []const u8,
    not: bool,
    /// For `call`: the nth call of so many.
    nth: u32 = 0,
    of: u32 = 0,
    /// The offset, size or count in `record` and what comes after it.
    number: u64 = 0,
};
const Set = std.AutoHashMapUnmanaged(u64, void);

const Entry = struct {
    name: []const u8,
    va: ?u64 = null,
    facts: []const Fact = &.{},
    found: []const u64 = &.{},
    done: bool = false,
};

/// Something code can refer to, and the fact that is for.
const Target = struct { va: u64, fact: usize };

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 3) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const bin = try Binary.parse(gpa, try cwd.readFileAlloc(io, args[1], gpa, .unlimited));
    const entries = try parseEntries(gpa, try cwd.readFileAlloc(io, args[2], gpa, .unlimited));

    // Entries that name others wait for those.
    while (true) {
        var ready: std.ArrayList(*Entry) = .empty;
        for (entries) |*e| if (!e.done and e.facts.len > 0 and try known(entries, e.*)) try ready.append(gpa, e);
        if (ready.items.len == 0) break;
        try resolve(gpa, bin, entries, ready.items);
    }

    var buf: [4096]u8 = undefined;
    var file_writer: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &file_writer.interface;
    var failed = false;
    for (entries) |e| {
        if (e.facts.len == 0 or !wanted(args[3..], e.name)) continue;
        const result = if (e.found.len == 0) "none" else if (e.found.len > 1) "several" else if (e.va == null) "new" else if (e.va.? == e.found[0]) "same" else "moved";
        try out.print("{s}\t{s}\t", .{ e.name, result });
        for (e.found[0..@min(e.found.len, 8)], 0..) |va, i| try out.print("{s}0x{x}", .{ if (i > 0) " " else "", va });
        if (e.va) |va| try out.print("\t0x{x}\n", .{va}) else try out.print("\t-\n", .{});
        if (e.found.len != 1) failed = true;
    }
    try out.flush();
    if (failed) std.process.exit(1);
}

fn wanted(names: []const [:0]const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return names.len == 0;
}

fn byName(entries: []Entry, name: []const u8) ?*Entry {
    for (entries) |*e| if (std.mem.eql(u8, e.name, name)) return e;
    return null;
}

/// Whether every entry that `e` names has been looked for.
fn known(entries: []Entry, e: Entry) !bool {
    for (e.facts) |f| {
        if (!f.kind.named()) continue;
        const other = byName(entries, f.what) orelse {
            std.debug.print("{s}: no entry {s}\n", .{ e.name, f.what });
            return error.BadFind;
        };
        if (other.facts.len == 0) {
            std.debug.print("{s}: {s} has no find of its own\n", .{ e.name, f.what });
            return error.BadFind;
        }
        if (!other.done) return false;
    }
    return true;
}

fn resolve(gpa: std.mem.Allocator, bin: Binary, entries: []Entry, ready: []const *Entry) !void {
    var facts: std.ArrayList(Fact) = .empty;
    for (ready) |e| try facts.appendSlice(gpa, e.facts);
    const sets = try gpa.alloc(Set, facts.items.len);
    @memset(sets, .empty);

    var targets: std.ArrayList(Target) = .empty;
    var strings: std.ArrayList(String) = .empty;
    // Pieces of functions whose callees are wanted.
    var callers: std.AutoHashMapUnmanaged(u64, std.ArrayList(usize)) = .empty;
    for (facts.items, 0..) |f, i| switch (f.kind) {
        .file, .text, .record, .literal => try findString(gpa, bin, f, i, &strings),
        .bytes, .callers, .size => {},
        .calls, .thunk => for (byName(entries, f.what).?.found) |va| try targets.append(gpa, .{ .va = va, .fact = i }),
        .calledby, .call, .usedby => for (byName(entries, f.what).?.found) |va| {
            const gop = try callers.getOrPut(gpa, va);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(gpa, i);
        },
    };
    // Code uses a short string's address directly; a panic location or a
    // &'static str is a record in data that holds it.
    for (strings.items) |s| if (facts.items[s.fact].kind == .text) try targets.append(gpa, .{ .va = s.va, .fact = s.fact });
    for (strings.items) |s| {
        const f = facts.items[s.fact];
        if (f.kind == .literal) try sets[s.fact].put(gpa, s.va - f.number, {});
    }
    try findRecords(gpa, bin, facts.items, strings.items, &targets);
    for (targets.items) |t| {
        const f = facts.items[t.fact];
        if (f.kind == .record) try sets[t.fact].put(gpa, t.va - f.number, {});
    }
    std.mem.sort(Target, targets.items, {}, struct {
        fn lessThan(_: void, a: Target, b: Target) bool {
            return a.va < b.va;
        }
    }.lessThan);

    // How many calls of each function in `callers` the scan has passed.
    var passed: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    for (bin.sections) |s| if (s.code) {
        var p: usize = 2;
        while (p + 4 <= s.bytes.len) : (p += 1) {
            // A rip-relative operand, or a call or jump. All end in the
            // displacement. A false one would have to hit a target.
            const op = s.bytes[p - 1];
            const goes = bin.branchAt(s, p);
            const branch = goes != null;
            if (op & 0xc7 != 0x05 and !branch) continue;
            const disp = std.mem.readInt(i32, s.bytes[p..][0..4], .little);
            const dest = if (goes) |g| g.dest else (s.va + p + 4) +% @as(u64, @bitCast(@as(i64, disp)));
            var t = firstTarget(targets.items, dest);
            while (t < targets.items.len and targets.items[t].va == dest) : (t += 1) {
                const f = targets.items[t].fact;
                const piece = bin.pieceAt(s.va + p);
                switch (facts.items[f].kind) {
                    .record => continue,
                    // Too small for the compiler to list it as a function.
                    .thunk => {
                        if (branch and !goes.?.call and piece == null) try sets[f].put(gpa, s.va + p - @as(usize, if (op == 0xe9) 1 else 2), {});
                        continue;
                    },
                    .calls => if (!branch) continue,
                    else => {},
                }
                try sets[f].put(gpa, (piece orelse continue).function, {});
            }
            if (callers.count() > 0) {
                const piece = bin.pieceAt(s.va + p) orelse continue;
                const list = callers.get(piece.function) orelse continue;
                // Windows doesn't list functions that need no unwinding.
                const callee = bin.pieceAt(dest);
                const starts = if (callee) |c| c.begin == dest else bin.isCode(dest);
                const nth = try passed.getOrPutValue(gpa, piece.function, 0);
                // Cold pieces don't count: where they sit is the linker's choice.
                const counts = branch and goes.?.call and starts and callee != null and piece.begin == piece.function;
                if (counts) nth.value_ptr.* += 1;
                for (list.items) |f| if (switch (facts.items[f].kind) {
                    .call => counts and nth.value_ptr.* == facts.items[f].nth,
                    .usedby => !branch,
                    else => branch and starts,
                }) try sets[f].put(gpa, dest, {});
            }
        }
    };

    var each = callers.iterator();
    while (each.next()) |c| for (c.value_ptr.items) |f| {
        if (facts.items[f].kind == .call and (passed.get(c.key_ptr.*) orelse 0) != facts.items[f].of) sets[f].clearRetainingCapacity();
    };

    var i: usize = 0;
    for (ready) |e| {
        const own = sets[i..][0..e.facts.len];
        i += e.facts.len;
        e.done = true;
        const first = for (e.facts, 0..) |f, n| {
            if (!f.not and !f.kind.narrows()) break n;
        } else return error.BadFind; // nothing to start from
        var found: std.ArrayList(u64) = .empty;
        var it = own[first].keyIterator();
        next: while (it.next()) |va| {
            for (e.facts, own) |f, set| {
                const holds = switch (f.kind) {
                    .usedby => refersNear(set, va.*, f.number),
                    .bytes => hasBytes(bin, va.* + f.number),
                    .callers => true, // below
                    .size => if (bin.pieceAt(va.*)) |piece| piece.end - piece.begin < f.number else false,
                    else => set.contains(va.*),
                };
                if (holds == f.not and f.kind != .callers) continue :next;
            }
            try found.append(gpa, va.*);
        }
        std.mem.sort(u64, found.items, {}, std.sort.asc(u64));
        for (e.facts) |f| if (f.kind == .callers) try keepCalled(gpa, bin, &found, f);
        e.found = found.items;
    }
}

/// Keep the functions called from `f.number` places. A scan of its own,
/// since who to count for is only known after the others.
fn keepCalled(gpa: std.mem.Allocator, bin: Binary, found: *std.ArrayList(u64), f: Fact) !void {
    var counts: std.AutoHashMapUnmanaged(u64, u64) = .empty;
    for (found.items) |va| try counts.put(gpa, va, 0);
    for (bin.sections) |s| if (s.code) {
        var p: usize = 1;
        while (p + 4 <= s.bytes.len) : (p += 1) {
            const goes = bin.branchAt(s, p) orelse continue;
            if (counts.getPtr(goes.dest)) |n| n.* += 1;
        }
    };
    var kept: usize = 0;
    for (found.items) |va| if ((counts.get(va).? == f.number) != f.not) {
        found.items[kept] = va;
        kept += 1;
    };
    found.shrinkRetainingCapacity(kept);
}

fn refersNear(refs: Set, va: u64, before: u64) bool {
    var it = refs.keyIterator();
    while (it.next()) |r| if (r.* <= va and va - r.* <= before) return true;
    return false;
}

/// A (pointer, length) at `va` of at most 64 bytes, all below 64: a list of
/// enum values.
fn hasBytes(bin: Binary, va: u64) bool {
    const pair = bin.bytesAt(va, 16) orelse return false;
    const len = std.mem.readInt(u64, pair[8..16], .little);
    if (len == 0 or len > 64) return false;
    const list = bin.bytesAt(std.mem.readInt(u64, pair[0..8], .little), len) orelse return false;
    for (list) |b| if (b >= 64) return false;
    return true;
}

fn firstTarget(ts: []const Target, va: u64) usize {
    var lo: usize = 0;
    var hi: usize = ts.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (ts[mid].va < va) lo = mid + 1 else hi = mid;
    }
    return lo;
}

/// Where a string is. For a path, `va` is its known end's start: the record
/// has to start at or before that and stop exactly at `end`.
const String = struct { va: u64, end: u64, fact: usize };

fn findString(gpa: std.mem.Allocator, bin: Binary, f: Fact, fact: usize, out: *std.ArrayList(String)) !void {
    // Paths are searched by file name, since their slashes vary.
    const name = if (f.kind == .file) f.what[if (std.mem.lastIndexOfScalar(u8, f.what, '/')) |s| s + 1 else 0..] else f.what;
    for (bin.sections) |s| {
        if (s.code) continue;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, s.bytes, from, name)) |m| : (from = m + 1) {
            const end = m + name.len;
            if (end < f.what.len) continue;
            const start = end - f.what.len;
            if (!samePath(s.bytes[start..end], f.what)) continue;
            try out.append(gpa, .{ .va = s.va + start, .end = s.va + end, .fact = fact });
        }
    }
}

fn samePath(have: []const u8, want: []const u8) bool {
    for (have, want) |a, b| if (a != b and !(a == '\\' and b == '/')) return false;
    return true;
}

/// (pointer, length) pairs in data that are one of the strings.
fn findRecords(gpa: std.mem.Allocator, bin: Binary, facts: []const Fact, strings: []const String, out: *std.ArrayList(Target)) !void {
    // By where they end: few strings, so most words are ruled out at once.
    var ends: std.AutoHashMapUnmanaged(u64, std.ArrayList(String)) = .empty;
    for (strings) |s| {
        const gop = try ends.getOrPut(gpa, s.end);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(gpa, s);
    }
    if (ends.count() == 0) return;
    for (bin.sections) |s| {
        if (s.code) continue;
        var p: usize = 0;
        while (p + 16 <= s.bytes.len) : (p += 8) {
            const len = std.mem.readInt(u64, s.bytes[p + 8 ..][0..8], .little);
            if (len == 0 or len > 1024) continue;
            const ptr = std.mem.readInt(u64, s.bytes[p..][0..8], .little);
            const list = ends.get(ptr +% len) orelse continue;
            // A longer path with this end is fine, a longer string isn't.
            for (list.items) |t| if (ptr == t.va or (ptr < t.va and facts[t.fact].kind == .file)) try out.append(gpa, .{ .va = s.va + p, .fact = t.fact });
        }
    }
}

fn parseEntries(gpa: std.mem.Allocator, text: []const u8) ![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len > 2 and line[0] == '[') {
            try out.append(gpa, .{ .name = line[1 .. std.mem.indexOfScalar(u8, line, ']') orelse return error.BadLine] });
        } else if (out.items.len > 0) {
            const e = &out.items[out.items.len - 1];
            if (value(line, "va")) |v| {
                e.va = std.fmt.parseInt(u64, v, 0) catch null;
            } else if (value(line, "find")) |v| {
                e.facts = try parseFacts(gpa, e.name, std.mem.trim(u8, v, "\""));
            }
        }
    }
    return out.items;
}

fn value(line: []const u8, key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, key)) return null;
    const rest = std.mem.trimStart(u8, line[key.len..], " ");
    if (rest.len == 0 or rest[0] != '=') return null;
    return std.mem.trim(u8, rest[1..], " ");
}

fn parseFacts(gpa: std.mem.Allocator, entry: []const u8, text: []const u8) ![]const Fact {
    var out: std.ArrayList(Fact) = .empty;
    var it = std.mem.splitSequence(u8, text, " & ");
    while (it.next()) |part| {
        const not = std.mem.startsWith(u8, part, "!");
        const p = part[@intFromBool(not)..];
        const colon = std.mem.indexOfScalar(u8, p, ':') orelse 0;
        const kind = std.meta.stringToEnum(Kind, p[0..colon]) orelse {
            std.debug.print("{s}: don't know \"{s}\"\n", .{ entry, part });
            return error.BadFind;
        };
        var f: Fact = .{ .kind = kind, .what = p[colon + 1 ..], .not = not };
        if (kind == .call) {
            const space = std.mem.indexOfScalar(u8, f.what, ' ') orelse return error.BadFind;
            const slash = std.mem.indexOfScalar(u8, f.what[0..space], '/') orelse return error.BadFind;
            f.nth = std.fmt.parseInt(u32, f.what[0..slash], 10) catch return error.BadFind;
            f.of = std.fmt.parseInt(u32, f.what[slash + 1 .. space], 10) catch return error.BadFind;
            f.what = f.what[space + 1 ..];
        }
        if (kind == .record or kind == .literal or kind == .usedby) if (std.mem.lastIndexOfScalar(u8, f.what, '-')) |dash| {
            f.number = std.fmt.parseInt(u64, f.what[dash + 1 ..], 0) catch return error.BadFind;
            f.what = f.what[0..dash];
        };
        if (kind == .bytes or kind == .callers or kind == .size) f.number = std.fmt.parseInt(u64, f.what, 0) catch return error.BadFind;
        try out.append(gpa, f);
    }
    return out.items;
}
