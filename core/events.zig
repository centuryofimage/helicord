//! Gateway events for plugins (docs/observers.md, "The event stream").
//!
//! One hook, on dispatch_apply, which every gateway event passes through
//! before Discord's reducers run. Its second argument is a batch: a Vec of
//! records (capacity, pointer, length). It runs on Discord's worker threads, so an
//! event a plugin wants is copied here and delivered later on the UI thread
//! (ui_thread.zig), where plugins can touch their state without locks.
//!
//! Changing an event takes a second hook, on decode: it turns the JSON into
//! typed changes before dispatch_apply, and those are what Discord shows.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");
const offsets = @import("offsets.zig");
const ui_thread = @import("ui_thread.zig");
const thread = @import("thread.zig");
const reload = @import("reload.zig");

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
var deliver: *const fn (on_ui: thread.Ui, e: *const Event) void = undefined;
/// Whether any plugin may change events of this name.
var edits: *const fn (name: []const u8) bool = undefined;

var record_size: usize = 0;
var record_name: usize = 0;
var record_json: usize = 0;
var record_sequence: usize = 0;
var records: offsets.Check = .{ .entry = "events.record_*", .without = "plugins get no gateway events", .misses = 50 };

/// In dev runs: events since login, for a reloaded core (reload.zig).
/// Messages aren't kept: they're private, and no plugin needs
/// old ones.
var history: std.ArrayList(*Event) = .empty;
var history_bytes: usize = 0;
const history_max = 32 << 20;

fn remember(e: *Event) bool {
    if (!log.dev() or std.mem.startsWith(u8, e.name, "MESSAGE_")) return false;
    // The login's own event is the one that can't be missed, so past the
    // limit the later ones are dropped.
    if (history_bytes + e.text.len > history_max) return false;
    history.append(gpa, e) catch return false;
    history_bytes += e.text.len;
    return true;
}

pub fn past(on_ui: thread.Ui, a: std.mem.Allocator) ![]reload.Past {
    drain(on_ui);
    const out = try a.alloc(reload.Past, history.items.len);
    for (out, history.items) |*o, e| o.* = .{ .sequence = e.sequence, .name = e.name.ptr, .name_len = e.name.len, .json = e.json.ptr, .json_len = e.json.len };
    return out;
}

pub fn forgetPast(_: thread.Ui) void {
    for (history.items) |e| free(e);
    history.clearAndFree(gpa);
    history_bytes = 0;
}

/// Give plugins the events an earlier core saw.
pub fn replay(on_ui: thread.Ui, list: []const reload.Past) void {
    for (list) |p| push(p.sequence, p.name[0..p.name_len], p.json[0..p.json_len]) catch return;
    drain(on_ui);
}

fn free(e: *Event) void {
    gpa.free(e.text);
    gpa.destroy(e);
}

/// Newest first; drained all at once and reversed.
var queue: std.atomic.Value(?*Event) = .init(null);

pub fn start(
    b: *const builds.Build,
    at: *const fn (u64) usize,
    wants: *const fn (name: []const u8) bool,
    may_edit: *const fn (name: []const u8) bool,
    editor: *const fn (name: []const u8, json: []u8) void,
    to: *const fn (on_ui: thread.Ui, e: *const Event) void,
) hook.Error!void {
    const e = b.events;
    record_size = @intCast(e.record_size.value);
    record_sequence = @intCast(e.record_sequence.value);
    record_name = @intCast(e.record_name.value);
    record_json = @intCast(e.record_json.value);
    wanted = wants;
    edits = may_edit;
    edit = editor;
    deliver = to;
    ui_thread.init(&drain);
    try hook.attach(at(e.dispatch_apply.va), Hooks);
    if (e.decode.known()) hook.attach(at(e.decode.va), Decode) catch log.info("events: could not hook events.decode, plugins can't change events", .{});
}

const Hooks = struct {
    pub const thread: hook.Thread = .any;
    pub fn enter(c: hook.Context) void {
        mem.forget();
        const batch = c.arg(1);
        const ptr = mem.read(usize, batch +% 8) orelse return;
        const len = mem.read(usize, batch +% 16) orelse return;
        // Far more than any batch seen; past this it isn't a Vec of records.
        if (len == 0 or len > 1 << 16 or !mem.readable(ptr, record_size)) return;
        records.saw(isEventName(slice(ptr + record_name + 8, 64) orelse ""));
        if (records.wrong()) return;
        var any = false;
        for (0..len) |i| any = read(ptr + i * record_size) or any;
        if (any) ui_thread.post();
    }
};

/// `MESSAGE_CREATE` and the like.
fn isEventName(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isUpper(c) and !std.ascii.isDigit(c) and c != '_') return false;
    return s.len > 3;
}

fn read(r: usize) bool {
    if (!mem.readable(r, record_size)) return false;
    // A Rust String: capacity, pointer, length.
    const name = slice(r + record_name + 8, 64) orelse return false;
    // In dev runs a later core may want what this one doesn't.
    if (!wanted(name) and (!log.dev() or std.mem.startsWith(u8, name, "MESSAGE_"))) return false;
    const json = slice(r + record_json, 64 << 20) orelse return false;
    // READY's payload isn't JSON text on 2.0.101321.
    if (json[0] != '{' and json[0] != '[') return false;
    const original = if (edits(name)) originals.take(json) else null;
    defer if (original) |o| gpa.free(o);
    push(@as(*align(1) const u64, @ptrFromInt(r + record_sequence)).*, name, original orelse json) catch return false;
    return true;
}

/// `decode(out, state, &route, json, json_len)`, for each event. A route
/// starts with the event's name (pointer, length).
const Decode = struct {
    pub const thread: hook.Thread = .any;
    pub fn enter(c: hook.Context) void {
        mem.forget();
        const route = c.arg(2);
        if (!mem.readable(route, 16)) return;
        const name = slice(route, 64) orelse return;
        if (!edits(name)) return;
        const ptr = c.arg(3);
        const len = c.arg(4);
        if (len < 2 or len > 1 << 20 or !mem.writable(ptr, len)) return;
        const json = @as([*]u8, @ptrFromInt(ptr))[0..len];
        if (json[0] != '{') return;
        const before = gpa.dupe(u8, json) catch return;
        edit(name, json);
        if (std.mem.eql(u8, before, json)) return gpa.free(before);
        originals.keep(before, std.hash.Wyhash.hash(0, json));
    }
};

/// What edited events said before, by a hash of what they say now, so that
/// plugins' own `event` sees what really came.
const Originals = struct {
    const Entry = struct { json: []u8 = &.{}, edited: u64 = 0 };
    entries: [32]Entry = @splat(.{}),
    next: usize = 0,
    held: std.atomic.Value(bool) = .init(false),

    fn lock(self: *Originals) void {
        while (self.held.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }

    /// Takes over `json`.
    fn keep(self: *Originals, json: []u8, edited: u64) void {
        self.lock();
        defer self.held.store(false, .release);
        const e = &self.entries[self.next];
        self.next = (self.next + 1) % self.entries.len;
        if (e.json.len > 0) gpa.free(e.json);
        e.* = .{ .json = json, .edited = edited };
    }

    /// The caller frees it.
    fn take(self: *Originals, json: []const u8) ?[]u8 {
        const edited = std.hash.Wyhash.hash(0, json);
        self.lock();
        defer self.held.store(false, .release);
        for (&self.entries) |*e| if (e.json.len == json.len and e.edited == edited) {
            defer e.* = .{};
            return e.json;
        };
        return null;
    }
};
var originals: Originals = .{};

test "plugins see an edited event as it came" {
    var o: Originals = .{};
    const now = "{\"id\":\"100\"}";
    o.keep(try gpa.dupe(u8, "{\"id\":\"123\"}"), std.hash.Wyhash.hash(0, now));
    try std.testing.expectEqual(null, o.take("{\"id\":\"456\"}"));
    const was = o.take(now).?;
    defer gpa.free(was);
    try std.testing.expectEqualStrings("{\"id\":\"123\"}", was);
    try std.testing.expectEqual(null, o.take(now));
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

/// After each `post`.
fn drain(on_ui: thread.Ui) void {
    var newest = queue.swap(null, .acquire);
    var first: ?*Event = null;
    while (newest) |e| {
        newest = e.next;
        e.next = first;
        first = e;
    }
    while (first) |e| {
        first = e.next;
        deliver(on_ui, e);
        if (!remember(e)) free(e);
    }
}

test "events come out in the order they went in" {
    const S = struct {
        var seen: [3]u64 = undefined;
        var n: usize = 0;
        fn take(_: thread.Ui, e: *const Event) void {
            seen[n] = e.sequence;
            n += 1;
            std.debug.assert(std.mem.eql(u8, e.name, "TYPING_START") and e.json[0] == '{');
        }
    };
    deliver = &S.take;
    for (1..4) |i| try push(i, "TYPING_START", "{}");
    drain(thread.forTest());
    try std.testing.expectEqualSlices(u64, &.{ 1, 2, 3 }, &S.seen);
}
