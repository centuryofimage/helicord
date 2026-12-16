//! Dev-mode element inspector: Ctrl+Shift+click anywhere in Discord, move
//! the mouse a little, and the log lists every Div under the cursor as a
//! watcher selector (`#id > N > N`), innermost first. Only with HELICORD_DEV.
//!
//! Without the mouse: write ids to `inspect.txt` beside helicord.dll, one per
//! line, and the log gets the tree under the first Div with each id (or
//! the first 8, for `id*`, or its parent, for `^id`, or what is at `@x,y`), with bounds (tools/live/inspect.sh). The file is removed once it's read.
//!
//! How: the click asks for an uncached frame (Window::refresh). During it,
//! the watcher's Div hook reports each Div's id and place in the tree, and
//! its return value, the Div's LayoutId; a hook on Window::layout_bounds,
//! which every Div's prepaint calls, gives each layout's bounds with scroll
//! offsets applied. Recording stops at the first gap in layout calls, the end
//! of that frame (a later small redraw, like a tooltip, would otherwise
//! replace it). The next mouse event after that looks up the cursor.
//!
//! Release builds of GPUI don't keep the source location that created an
//! element, so ids and child indices are what we get; they're also what the
//! watcher matches on.

const std = @import("std");
const os = @import("os");
const builds = @import("../builds.zig");
const hook = @import("../hook.zig");
const log = @import("../log.zig");
const watch = @import("../watch.zig");
const element = @import("element.zig");
const files = @import("../files.zig");
const ui_thread = @import("../ui_thread.zig");
const thread = @import("../thread.zig");

const none = std.math.maxInt(u32);

const Rec = struct {
    parent: u32,
    /// Index among the parent's Div children.
    index: u32,
    depth: u16,
    id_len: u8,
    id: [61]u8,
    layout: u64 = 0,
    /// The number in the element_id, if it has one: an id, an index, a hash.
    number: ?u64 = null,
};

const max_recs = 1 << 15;
var recs: [max_recs]Rec = undefined;
var rec_count: u32 = 0;

const Placed = struct { layout: u64, bounds: element.Bounds };
var placed: [max_recs]Placed = undefined;
var placed_count: u32 = 0;

/// Records are taken while armed (from the click until the report)...
var armed = false;
/// ...and not after the recorded frame ended.
var frozen = false;
/// The record of each Div being laid out, innermost last.
var open: [256]u32 = undefined;
var open_depth: usize = 0;
/// When, in microseconds.
var last_call: u64 = 0;

var enabled = false;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize) hook.Error!void {
    if (!log.dev()) return;
    try hook.attach(at(b.gpui.layout_bounds.va), BoundsHook);
    enabled = true;
    log.info("inspect: Ctrl+Shift+click, then move the mouse, to list the Divs under the cursor", .{});
}

const request_file = "inspect.txt";
var polling = false;
const Ui = thread.Ui;
var request: [1024]u8 = undefined;
var request_len: usize = 0;

/// Look for that file, and reload.zig's, twice a second. Dev runs only.
pub fn listen(on_ui: Ui) void {
    if (log.dev() and !polling) polling = ui_thread.after(on_ui, 500, 0, null, &pollFile);
}

fn pollFile(on_ui: Ui, _: usize, _: ?*anyopaque) void {
    if (@import("../reload.zig").check(on_ui)) return;
    polling = ui_thread.after(on_ui, 500, 0, null, &pollFile);
    if (armed) return;
    const s = files.read(std.heap.smp_allocator, request_file, request.len) orelse return;
    defer std.heap.smp_allocator.free(s);
    files.remove(request_file);
    request_len = @min(s.len, request.len);
    @memcpy(request[0..request_len], s[0..request_len]);
    if (!arm()) return;
    @import("input.zig").redraw(on_ui);
    _ = ui_thread.after(on_ui, 300, 0, null, &answer);
}

fn answer(_: Ui, _: usize, _: ?*anyopaque) void {
    armed = false;
    buildTable();
    var ids = std.mem.tokenizeAny(u8, request[0..request_len], " \r\n");
    while (ids.next()) |id| dump(id);
    log.info("inspect: done, {d} Divs in the frame", .{rec_count});
}

/// The tree under the first Div called `id`, the first 8 for `id*`, or
/// its parent for `^id`. `/` is the top of every large tree, `@x,y` what's
/// under that point of the window.
fn dump(wanted: []const u8) void {
    if (std.mem.eql(u8, wanted, "@where")) {
        log.info("inspect: server {d} channel {d}", .{ watch.current_guild, watch.current_channel });
        return;
    }
    if (std.mem.startsWith(u8, wanted, "@")) {
        const comma = std.mem.indexOfScalar(u8, wanted, ',') orelse return;
        const x = std.fmt.parseFloat(f32, wanted[1..comma]) catch return;
        const y = std.fmt.parseFloat(f32, wanted[comma + 1 ..]) catch return;
        return report(.{ x, y });
    }
    if (std.mem.eql(u8, wanted, "/")) {
        // The Divs with nothing above them: the window itself, list items.
        for (recs[0..rec_count], 0..) |*r, i| if (r.parent == none) {
            const b = boundsOf(r.layout) orelse element.Bounds{};
            if (b.w >= 1000) tree(i, 5);
        };
        return;
    }
    const around = std.mem.startsWith(u8, wanted, "^");
    var id = std.mem.trimStart(u8, wanted, "^");
    // `name*` is many of them; `name-*` one whose id ends in numbers.
    const many = std.mem.endsWith(u8, id, "*") and !std.mem.endsWith(u8, id, "-*") or std.mem.endsWith(u8, id, "**");
    if (many) id = id[0 .. id.len - 1];
    var n: usize = 0;
    for (recs[0..rec_count], 0..) |*r, i| {
        if (!@import("../watch.zig").idMatches(id, r.id[0..r.id_len])) continue;
        if (around and r.parent != none) {
            var buf: [256]u8 = undefined;
            log.info("inspect: {s}, the parent of #{s}:", .{ selector(r.parent, &buf), id });
            tree(r.parent, 2);
        } else tree(i, 40);
        n += 1;
        if (n == @as(usize, if (many) 8 else 1)) break;
    }
    if (n == 0) log.info("inspect: no #{s} in this frame", .{id});
}

fn tree(first: usize, max_depth: u16) void {
    const pad: [40]u8 = @splat(' ');
    for (recs[first..rec_count], 0..) |*r, n| {
        if (n > 0 and r.depth <= recs[first].depth) break;
        if (r.depth - recs[first].depth > max_depth) continue;
        if (n == 400) return log.info("inspect:   ...", .{});
        const b = boundsOf(r.layout) orelse element.Bounds{};
        var num: [32]u8 = undefined;
        const number = if (r.number) |v| std.fmt.bufPrint(&num, " number {d}", .{v}) catch "" else "";
        const in = @min(pad.len, 2 * (r.depth - recs[first].depth));
        log.info("inspect:   {s}{d} {s}{s}  ({d:.0},{d:.0} {d:.0}x{d:.0}){s}", .{ pad[0..in], r.index, if (r.id_len > 0) "#" else "", r.id[0..r.id_len], b.x, b.y, b.w, b.h, number });
    }
}

/// Called by every layout-time hook; false once the recorded frame is over.
/// A gap of more than 3 ms since the last call means a new frame.
fn tick() bool {
    if (frozen) return false;
    const t = os.nowMicros();
    if (t - last_call > 3000 and placed_count > 0) {
        frozen = true;
        return false;
    }
    last_call = t;
    return true;
}

/// From the watcher, as a Div starts laying out.
pub fn divEnter(on_ui: Ui, id: ?[]const u8, index: u32, number: ?u64) void {
    listen(on_ui);
    if (!armed or !tick()) return;
    if (open_depth == open.len) {
        open_depth += 1;
        return;
    }
    const parent = if (open_depth > 0) open[open_depth - 1] else none;
    var r: Rec = .{ .parent = parent, .index = index, .depth = @intCast(open_depth), .id_len = 0, .id = undefined, .number = number };
    if (id) |s| {
        r.id_len = @intCast(@min(s.len, r.id.len));
        @memcpy(r.id[0..r.id_len], s[0..r.id_len]);
    }
    const i = rec_count;
    if (i < max_recs) {
        recs[i] = r;
        rec_count += 1;
    }
    open[open_depth] = if (i < max_recs) i else none;
    open_depth += 1;
}

/// From the watcher, as that Div returns its LayoutId.
pub fn divLeave(layout: u64) void {
    if (!armed or frozen or open_depth == 0) return;
    open_depth -= 1;
    if (open_depth >= open.len) return;
    const i = open[open_depth];
    if (i != none) recs[i].layout = layout;
}

var bounds_out: usize = 0;
var bounds_layout: u64 = 0;

const BoundsHook = struct {
    pub const thread: hook.Thread = .ui;

    pub fn enter(_: Ui, c: hook.Context) void {
        if (!armed or frozen) return;
        bounds_out = c.arg(0);
        bounds_layout = c.arg(2);
    }

    pub fn leave(_: Ui, _: hook.Context) void {
        if (!armed or bounds_out == 0) return;
        defer bounds_out = 0;
        if (!tick()) return;
        if (placed_count < max_recs) {
            placed[placed_count] = .{ .layout = bounds_layout, .bounds = @as(*const element.Bounds, @ptrFromInt(bounds_out)).* };
            placed_count += 1;
        }
    }
};

/// Ctrl+Shift+click: start recording. True if the window should refresh.
pub fn arm() bool {
    if (!enabled) return false;
    armed = true;
    frozen = false;
    rec_count = 0;
    placed_count = 0;
    open_depth = 0;
    last_call = os.nowMicros();
    log.info("inspect: recording the next frame", .{});
    return true;
}

/// On every mouse event: once a frame has been recorded and finished, list
/// what's under `at`.
pub fn poll(at: [2]f32) void {
    if (!armed or placed_count == 0) return;
    if (!frozen and os.nowMicros() - last_call < 30_000) return;
    armed = false;
    report(at);
}

/// layout -> index in `placed`, open addressing; later records win.
var table: [1 << 16]u32 = undefined;

fn slot(layout: u64) usize {
    return @intCast((layout *% 0x9e3779b97f4a7c15) >> 48);
}

fn buildTable() void {
    @memset(&table, none);
    for (placed[0..placed_count], 0..) |p, j| {
        var s = slot(p.layout);
        while (table[s] != none and placed[table[s]].layout != p.layout) s = (s + 1) % table.len;
        table[s] = @intCast(j);
    }
}

fn report(at: [2]f32) void {
    buildTable();
    log.info("inspect: {d} Divs, {d} bounds; under {d:.0},{d:.0}, innermost first:", .{ rec_count, placed_count, at[0], at[1] });
    var shown: usize = 0;
    var innermost: ?u32 = null;
    var i = rec_count;
    while (i > 0 and shown < 60) {
        i -= 1;
        const r = &recs[i];
        const b = boundsOf(r.layout) orelse continue;
        if (at[0] < b.x or at[0] >= b.x + b.w or at[1] < b.y or at[1] >= b.y + b.h) continue;
        if (innermost == null or r.depth > recs[innermost.?].depth) innermost = i;
        var buf: [256]u8 = undefined;
        log.info("inspect:   {s}  ({d:.0},{d:.0} {d:.0}x{d:.0})", .{ selector(i, &buf), b.x, b.y, b.w, b.h });
        shown += 1;
    }
    if (shown == 0) log.info("inspect:   nothing recorded there", .{});
    // The innermost Div's own Div children, to show what's around the spot.
    const top = innermost orelse return;
    var buf: [256]u8 = undefined;
    log.info("inspect: children of {s}:", .{selector(top, &buf)});
    var n: usize = 0;
    for (recs[top + 1 .. rec_count], top + 1..) |c, j| {
        if (c.parent != top or n >= 24) continue;
        n += 1;
        const b = boundsOf(c.layout) orelse element.Bounds{};
        log.info("inspect:   > {d} {s}  ({d:.0},{d:.0} {d:.0}x{d:.0})", .{ c.index, if (c.id_len > 0) recs[j].id[0..c.id_len] else "", b.x, b.y, b.w, b.h });
    }
    if (n == 0) log.info("inspect:   none (its content isn't Divs)", .{});
}

/// The latest bounds recorded for a layout.
fn boundsOf(layout: u64) ?element.Bounds {
    if (layout == 0) return null;
    var s = slot(layout);
    while (table[s] != none) : (s = (s + 1) % table.len) {
        if (placed[table[s]].layout == layout) return placed[table[s]].bounds;
    }
    return null;
}

/// `#id > a > b` from the nearest ancestor with an id, or `(root) > ...`.
fn selector(i: u32, buf: []u8) []const u8 {
    var path: [32]u32 = undefined;
    var n: usize = 0;
    var cur = i;
    while (cur != none and n < path.len) {
        const r = &recs[cur];
        if (r.id_len > 0) break;
        path[n] = r.index;
        n += 1;
        cur = r.parent;
    }
    var w = std.Io.Writer.fixed(buf);
    if (cur != none and n < path.len) {
        const r = &recs[cur];
        w.print("#{s}", .{r.id[0..r.id_len]}) catch {};
    } else w.writeAll("(no id above)") catch {};
    while (n > 0) {
        n -= 1;
        w.print(" > {d}", .{path[n]}) catch {};
    }
    return w.buffered();
}
