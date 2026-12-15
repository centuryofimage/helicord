//! Gateway events for plugins (docs/observers.md, "The event stream").
//!
//! One hook, on dispatch_apply, which every gateway event passes through
//! before Discord's reducers run. Its second argument is a batch: a Vec of
//! records (capacity, pointer, length). It runs on Discord's worker threads, so an
//! event a plugin wants is copied here and delivered later on the UI thread
//! (ui_thread.zig), where plugins can touch their state without locks.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");
const ui_thread = @import("ui_thread.zig");

const gpa = std.heap.smp_allocator;

pub const Event = struct {
    next: ?*Event = null,
    sequence: u64,
    /// Both NUL-terminated, in one allocation after this struct's own.
    name: [:0]const u8,
    json: [:0]const u8,
    text: []u8,
};

/// Whether any plugin wants events of this name. Called on worker threads.
var wanted: *const fn (name: []const u8) bool = undefined;
/// Lets plugins change the payload in place. Called on worker threads.
var edit: *const fn (name: []const u8, json: []u8) void = undefined;
var deliver: *const fn (e: *const Event) void = undefined;

var record_size: usize = 0;
var record_name: usize = 0;
var record_json: usize = 0;
var record_sequence: usize = 0;

/// Newest first; drained all at once and reversed.
var queue: std.atomic.Value(?*Event) = .init(null);

pub fn start(
    b: *const builds.Build,
    at: *const fn (u64) usize,
    wants: *const fn (name: []const u8) bool,
    edits: *const fn (name: []const u8, json: []u8) void,
    to: *const fn (e: *const Event) void,
) hook.Error!void {
    const e = b.events;
    record_size = @intCast(e.record_size.value);
    record_sequence = @intCast(e.record_sequence.value);
    record_name = @intCast(e.record_name.value);
    record_json = @intCast(e.record_json.value);
    wanted = wants;
    edit = edits;
    deliver = to;
    ui_thread.init(&drain);
    try hook.attach(at(e.dispatch_apply.va), Hooks);
}

const Hooks = struct {
    pub fn enter(c: hook.Context) void {
        mem.forget();
        const batch = c.arg(1);
        const ptr = mem.read(usize, batch + 8) orelse return;
        const len = mem.read(usize, batch + 16) orelse return;
        // Far more than any batch seen; past this it isn't a Vec of records.
        if (len == 0 or len > 1 << 16 or !mem.readable(ptr, record_size)) return;
        var any = false;
        for (0..len) |i| any = read(ptr + i * record_size) or any;
        if (any) ui_thread.post();
    }
};

fn read(r: usize) bool {
    if (!mem.readable(r, record_size)) return false;
    // A Rust String: capacity, pointer, length.
    const name = slice(r + record_name + 8, 64) orelse return false;
    if (!wanted(name)) return false;
    const json = slice(r + record_json, 64 << 20) orelse return false;
    // READY's payload isn't JSON text on 2.0.101321.
    if (json[0] != '{' and json[0] != '[') return false;
    push(@as(*align(1) const u64, @ptrFromInt(r + record_sequence)).*, name, json) catch return false;
    // After the copy, so plugins' own `event` sees what really came.
    if (mem.writable(@intFromPtr(json.ptr), json.len)) edit(name, @constCast(json));
    return true;
}

/// (pointer, length) at `p`.
fn slice(p: usize, max: usize) ?[]const u8 {
    const ptr = @as(*align(1) const usize, @ptrFromInt(p)).*;
    const len = @as(*align(1) const usize, @ptrFromInt(p + 8)).*;
    if (len == 0 or len > max or !mem.readable(ptr, len)) return null;
    return @as([*]const u8, @ptrFromInt(ptr))[0..len];
}

fn push(sequence: u64, name: []const u8, json: []const u8) !void {
    const text = try gpa.alloc(u8, name.len + json.len + 2);
    errdefer gpa.free(text);
    @memcpy(text[0..name.len], name);
    text[name.len] = 0;
    const j = text[name.len + 1 ..];
    @memcpy(j[0..json.len], json);
    j[json.len] = 0;
    const e = try gpa.create(Event);
    e.* = .{ .sequence = sequence, .name = text[0..name.len :0], .json = j[0..json.len :0], .text = text };
    e.next = queue.load(.monotonic);
    while (queue.cmpxchgWeak(e.next, e, .release, .monotonic)) |now| e.next = now;
}

/// On the UI thread, after each `post`.
fn drain() void {
    var newest = queue.swap(null, .acquire);
    var first: ?*Event = null;
    while (newest) |e| {
        newest = e.next;
        e.next = first;
        first = e;
    }
    while (first) |e| {
        first = e.next;
        deliver(e);
        gpa.free(e.text);
        gpa.destroy(e);
    }
}

test "events come out in the order they went in" {
    const S = struct {
        var seen: [3]u64 = undefined;
        var n: usize = 0;
        fn take(e: *const Event) void {
            seen[n] = e.sequence;
            n += 1;
            std.debug.assert(std.mem.eql(u8, e.name, "TYPING_START") and e.json[0] == '{');
        }
    };
    deliver = &S.take;
    for (1..4) |i| try push(i, "TYPING_START", "{}");
    drain();
    try std.testing.expectEqualSlices(u64, &.{ 1, 2, 3 }, &S.seen);
}
