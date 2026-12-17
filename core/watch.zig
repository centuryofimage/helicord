//! The element watcher (docs/design.md, "Element watcher"): find Divs by id as
//! GPUI lays them out and add our elements to them. Port of
//! tools/live/probes/dom-watch.js.
//!
//! One hook, on the closure inside Div::request_layout. It runs once per Div
//! per layout, before the Div's children are laid out, with &mut Div.children
//! at env+0x280. Children are laid out from inside it, so a stack pushed on
//! enter and popped on leave gives each Div's ancestry.
//!
//! A Div's id is its aria author_id, else the string in its element_id
//! (leyline components such as Button set only that). A selector is a chain
//! of steps joined by `>`, each the direct parent of the next: `#id` (a Div
//! with that id; `#name-*` for ids ending in numbers) or `N` (the Nth Div child of the step before), as in
//! `#account-row > #el` or `#settings-footer-version > 0`. The inspector
//! (inspect.zig) prints them.
//!
//! Rows also carry a number: an element_id made from a name and an integer
//! holds the user, channel or guild id the row is for. That's a row's key,
//! and it's how a rule adds something different to each row.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");
const offsets = @import("offsets.zig");
const rust = @import("rust.zig");
const full_tree = @import("full_tree.zig");
const element = @import("ui/element.zig");
const inspect = @import("ui/inspect.zig");
const ui_thread = @import("ui_thread.zig");
const thread = @import("thread.zig");

pub const Step = union(enum) { id: []const u8, index: u32 };

pub const Selector = struct {
    /// Outermost first; the last step is the Div that matches.
    steps: []const Step,
    /// As written, for the log.
    text: []const u8,

    /// Checked at compile time.
    pub fn parse(comptime text: []const u8) Selector {
        comptime {
            var buf: [16]Step = undefined;
            const n = parseSteps(text, &buf) orelse
                @compileError("selector \"" ++ text ++ "\": steps are #id or a number joined by >, starting with #id");
            const final = buf[0..n].*;
            return .{ .steps = &final, .text = text };
        }
    }

    /// At runtime (plugins). Steps go in `buf` and point into `text`; both
    /// must outlive the selector.
    pub fn parseRuntime(text: []const u8, buf: []Step) ?Selector {
        const n = parseSteps(text, buf) orelse return null;
        return .{ .steps = buf[0..n], .text = text };
    }
};

fn parseSteps(text: []const u8, out: []Step) ?usize {
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, text, '>');
    while (it.next()) |part| {
        if (n == out.len) return null;
        const p = std.mem.trim(u8, part, " ");
        if (p.len >= 2 and p[0] == '#') {
            out[n] = .{ .id = p[1..] };
        } else {
            out[n] = .{ .index = std.fmt.parseInt(u32, p, 10) catch return null };
        }
        n += 1;
    }
    if (n == 0 or out[0] != .id) return null;
    return n;
}

/// What to add where.
pub const Rule = struct {
    selector: Selector,
    add: union(enum) {
        /// One of our elements (element.zig).
        element: AnyElement,
        /// Asked for an element at every match, with the key; null adds
        /// nothing there.
        keyed: struct { ctx: usize, make: *const fn (on_ui: thread.Ui, ctx: usize, key: u64) ?AnyElement },
        /// Nothing: the Div itself goes, where this says so.
        hide: struct { ctx: usize, hidden: *const fn (on_ui: thread.Ui, ctx: usize, key: u64) bool },
    },
    /// Off: the rule adds nothing (the Helicord page's toggles).
    enabled: bool = true,
    /// Put it first among the children instead of last.
    prepend: bool = false,
    /// Matches since start, for the log.
    hits: u64 = 0,
};

/// Offsets and functions, resolved from the build file at init.
var children_off: usize = 0; // env -> &mut Div.children
var interactivity_off: usize = 0; // below &children
var author_id_off: usize = 0;
var element_id_off: usize = 0;
var numbered_tag: u8 = 0;
var ids: offsets.Check = .{ .entry = "gpui.div_layout_env_children, div_interactivity, author_id, element_id", .without = "nothing is added to Discord's UI", .misses = 5000 };
var numbers: offsets.Check = .{ .entry = "gpui.element_id_numbered", .without = "nothing is added to rows of people and channels", .misses = 20 };
var push_child: *const fn (*anyopaque, *AnyElement) callconv(.c) void = undefined;

var rule_store: [64]Rule = undefined;
var rule_count: usize = 0;

/// Add a rule; null when full. Before Discord shows the UI (at startup).
pub fn add(_: thread.Ui, r: Rule) ?*Rule {
    if (rule_count == rule_store.len) return null;
    rule_store[rule_count] = r;
    rule_count += 1;
    return &rule_store[rule_count - 1];
}

pub fn rules() []Rule {
    return rule_store[0..rule_count];
}

const AnyElement = element.AnyElement;
const Ui = thread.Ui;

const Frame = struct {
    id: ?[]const u8,
    /// Index among the parent's Div children.
    index: u32,
    div_children: u32 = 0,
    /// Its own number, or the nearest one above it; 0 if none.
    key: u64 = 0,
    number: ?u64 = null,
};

/// Context menus (menus.zig).
pub const Menu = struct {
    /// A row of menu `number` is being laid out, inside the Div numbered `parent`.
    row: *const fn (on_ui: Ui, number: u64, item: []const u8, parent: u64) void,
    /// The `i`th element to add to the Div with this number.
    fill: *const fn (on_ui: Ui, parent: u64, i: usize) ?AnyElement,
    /// Whether one may be about to show up, which makes it worth looking for.
    expected: *const fn (on_ui: Ui) bool,
};
var menu: ?Menu = null;

pub fn onMenu(_: Ui, m: Menu) void {
    menu = m;
}

/// `cm<number>-root-<item>`.
fn menuRow(id: []const u8) ?struct { u64, []const u8 } {
    if (!std.mem.startsWith(u8, id, "cm")) return null;
    const dash = std.mem.indexOfScalar(u8, id, '-') orelse return null;
    const root = "-root-";
    if (!std.mem.startsWith(u8, id[dash..], root)) return null;
    return .{ std.fmt.parseInt(u64, id[2..dash], 10) catch return null, id[dash + root.len ..] };
}

test menuRow {
    const n, const item = menuRow("cm7-root-mark-unread").?;
    try std.testing.expectEqual(7, n);
    try std.testing.expectEqualStrings("mark-unread", item);
    try std.testing.expectEqual(null, menuRow("cm-root-x"));
    try std.testing.expectEqual(null, menuRow("cm7-sub-x"));
    try std.testing.expectEqual(null, menuRow("cmd"));
}

/// Who each DM is with, by channel, as the DM list shows them: the login event
/// that has this isn't JSON, and READY_SUPPLEMENTAL may come without.
var dm_users: std.AutoHashMapUnmanaged(u64, u64) = .empty;

pub fn dmUser(_: Ui, channel: u64) ?u64 {
    return dm_users.get(channel);
}

fn noteDm(channel: u64, user: u64) void {
    // A row without a user's number inherits the channel's.
    if (channel == 0 or user == channel) return;
    dm_users.put(std.heap.smp_allocator, channel, user) catch {};
}

test "who a DM is with" {
    const on_ui = thread.forTest();
    defer thread.started();
    defer dm_users.clearAndFree(std.heap.smp_allocator);
    noteDm(90, 1);
    noteDm(91, 91);
    noteDm(0, 2);
    try std.testing.expectEqual(1, dmUser(on_ui, 90));
    try std.testing.expectEqual(null, dmUser(on_ui, 91));
    try std.testing.expectEqual(null, dmUser(on_ui, 0));
}

/// The server and channel last laid out, from ids Discord gives their lists.
pub var current_guild: u64 = 0;
pub var current_channel: u64 = 0;

/// The Divs being laid out, outermost first.
var stack: [256]Frame = undefined;
var depth: usize = 0;
/// The window being laid out, for a rule's `make`.
pub var window: usize = 0;
/// Calls that went past the stack's size, so leave() stays balanced.
var overflow: usize = 0;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize) hook.Error!void {
    children_off = b.gpui.div_layout_env_children.value;
    interactivity_off = b.gpui.div_interactivity.value;
    author_id_off = b.gpui.author_id.value;
    element_id_off = b.gpui.element_id.value;
    numbered_tag = @intCast(b.gpui.element_id_numbered.value);
    push_child = @ptrFromInt(at(b.gpui.div_children_push.va));
    try hook.attach(at(b.gpui.div_layout_closure.va), Hooks);
}

const Hooks = struct {
    pub const thread: hook.Thread = .ui;

    pub fn enter(on_ui: Ui, c: hook.Context) void {
        if (depth == 0) {
            mem.forget();
            ui_thread.ensure(on_ui);
            full_tree.want(on_ui, c.arg(1));
        }
        if (depth == stack.len) {
            overflow += 1;
            return;
        }
        const env = c.arg(0);
        window = c.arg(1);
        const children = mem.read(usize, env +% children_off) orelse 0;
        const id = if (children != 0) readId(children) else null;

        const parent: ?*Frame = if (depth > 0) &stack[depth - 1] else null;
        const index: u32 = if (parent) |p| blk: {
            defer p.div_children += 1;
            break :blk p.div_children;
        } else 0;
        const number = if (children != 0) rawNumber(children) else null;
        ids.saw(id != null);
        if (id) |s| if (std.mem.eql(u8, s, numbered_id)) numbers.saw(number != null);
        const key = ownKey(id, number) orelse if (parent) |p| p.key else 0;
        stack[depth] = .{ .id = id, .index = index, .key = key, .number = number };
        if (id) |s| note(s, key);
        if (id) |s| if (parent) |p| if (std.mem.eql(u8, s, dm_avatar_id)) noteDm(p.key, key);
        depth += 1;
        inspect.divEnter(on_ui, id, index, number);

        if (children == 0) return;
        if (menu) |m| {
            if (id) |s| if (menuRow(s)) |row| if (parent) |p| if (p.number) |n| m.row(on_ui, row[0], row[1], n);
            if (number) |n| {
                if (m.expected(on_ui)) if (id) |s| if (std.mem.eql(u8, s, hashed_id)) findMenu(on_ui, m, children, n);
                var i: usize = 0;
                while (m.fill(on_ui, n, i)) |e| : (i += 1) {
                    var any = e;
                    push_child(@ptrFromInt(children), &any);
                }
            }
        }
        for (rules()) |*r| {
            if (!r.enabled or !matches(r.selector, stack[0..depth])) continue;
            append(on_ui, env, children, r, key);
        }
    }

    pub fn leave(_: Ui, c: hook.Context) void {
        if (overflow > 0) {
            overflow -= 1;
            return;
        }
        if (depth > 0) depth -= 1;
        // The closure returns the Div's LayoutId.
        inspect.divLeave(c.cpu().rax);
    }
};

/// Discord places a menu by the size it has in its first frame, so ours have to
/// be in that one. The rows are components there, without ids, but the Div
/// each will turn into is already built, a little after it in GPUI's arena.
fn findMenu(on_ui: Ui, m: Menu, children: usize, parent: u64) void {
    const items, _ = childList(children) orelse return;
    if (items.len < 3) return;
    var found = false;
    for (items, 0..) |e, i| {
        // Menus start with a few things that aren't rows.
        if (!found and i == 6) return;
        const row = rowAfter(@intFromPtr(e.data)) orelse continue;
        found = true;
        m.row(on_ui, row[0], row[1], parent);
    }
}

/// 0x1eb8 was the farthest on 2.0.101652.
const row_distance = 0x2000;

fn rowAfter(data: usize) ?struct { u64, []const u8 } {
    if (data % 8 != 0 or !mem.readable(data, row_distance)) return null;
    var at: usize = data + interactivity_off;
    while (at < data + row_distance) : (at += 8) {
        // Most words aren't pointers: skip those before asking about them.
        const word = @as(*const usize, @ptrFromInt(at - interactivity_off)).*;
        if (word < 1 << 16 or word >= 1 << 47 or word % 8 != 0) continue;
        if (menuRow(readId(at) orelse continue)) |row| return row;
    }
    return null;
}

/// `name`, or `name-*` for ids that end in numbers, like
/// `chat-messages-<channel>-<message>`.
pub fn idMatches(want: []const u8, have: []const u8) bool {
    if (!std.mem.endsWith(u8, want, "*")) return std.mem.eql(u8, want, have);
    const prefix = want[0 .. want.len - 1];
    if (!std.mem.startsWith(u8, have, prefix) or have.len == prefix.len) return false;
    for (have[prefix.len..]) |c| if (!std.ascii.isDigit(c) and c != '-') return false;
    return true;
}

test "ids that end in numbers" {
    try std.testing.expect(idMatches("chat-messages-*", "chat-messages-12-34"));
    try std.testing.expect(!idMatches("chat-messages-*", "chat-messages-section"));
    try std.testing.expect(!idMatches("chat-messages-*", "chat-messages-"));
    try std.testing.expect(!idMatches("msg", "msg-1"));
}

/// Whether the innermost Divs of `frames` (the current one last) are the
/// selector's steps. A number is only for a Div without an id, as the inspector
/// prints them.
fn matches(s: Selector, frames: []const Frame) bool {
    if (frames.len < s.steps.len) return false;
    const tail = frames[frames.len - s.steps.len ..];
    for (s.steps, tail) |step, f| switch (step) {
        .id => |want| {
            const have = f.id orelse return false;
            if (!idMatches(want, have)) return false;
        },
        .index => |n| if (f.id != null or f.index != n) return false,
    };
    return true;
}

fn append(on_ui: Ui, env: usize, children: usize, r: *Rule, key: u64) void {
    switch (r.add) {
        .element => |e| {
            var any = e;
            push_child(@ptrFromInt(children), &any);
            if (r.prepend) toFront(children, e.data);
        },
        .hide => |k| if (!k.hidden(on_ui, k.ctx, key) or !hide(env, children)) return,
        .keyed => |k| {
            var any = k.make(on_ui, k.ctx, key) orelse return;
            const data = any.data;
            push_child(@ptrFromInt(children), &any);
            if (r.prepend) toFront(children, data);
        },
    }
    r.hits += 1;
    if (r.hits == 1) log.info("watch: first match for {s}", .{r.selector.text});
}

/// Div.children is a SmallVec<[AnyElement; 2]>: 64 bytes of inline data,
/// then the capacity; it's the length while inline (capacity <= 2), and
/// past that the data holds the heap pointer and length.
const inline_cap = 2;
const smallvec_cap = 0x40;
var prepend_failed = false;

/// The elements, and where their number is kept. Null if it doesn't look like one.
fn childList(children: usize) ?struct { []AnyElement, *usize } {
    const cap = mem.read(usize, children + smallvec_cap) orelse return null;
    if (cap <= inline_cap) return .{ @as([*]AnyElement, @ptrFromInt(children))[0..cap], @ptrFromInt(children + smallvec_cap) };
    const len = mem.read(usize, children + 8) orelse return null;
    const items = mem.read(usize, children) orelse return null;
    if (len > cap or len > 4096 or (len > 0 and !mem.readable(items, len * @sizeOf(AnyElement)))) return null;
    return .{ @as([*]AnyElement, @ptrFromInt(items))[0..len], @ptrFromInt(children + 8) };
}

/// The Div's Style is at the start of the closure's environment, already
/// computed. GPUI computes it again to paint, so `display: none` there only
/// takes away the Div's room: its children have to go too, or they'd still be
/// painted, in no space.
fn hide(env: usize, children: usize) bool {
    const items, const len = childList(children) orelse return false;
    if (!element.hideStyle(env)) return false;
    // The elements are the arena's, which drops them after the frame. Each also
    // counts as a user of the arena's "still alive" flag (an Rc).
    for (items) |e| {
        const users: *usize = @ptrCast(@alignCast(@constCast(e.valid)));
        if (users.* > 1 and e.valid != element.immortal()) users.* -= 1;
    }
    len.* = 0;
    return true;
}

test "hiding a Div takes its children out" {
    var env: [0x278]u8 align(8) = @splat(0);
    var alive: [3]usize = .{ 5, 1, 1 };
    const one: AnyElement = .{ .valid = &alive, .data = &alive, .vtable = &alive };
    // Two inside the SmallVec, then four on the heap.
    var few: extern struct { items: [2]AnyElement, cap: usize } = .{ .items = .{ one, one }, .cap = 2 };
    env[element.style_display] = 1;
    try std.testing.expect(hide(@intFromPtr(&env), @intFromPtr(&few)));
    try std.testing.expectEqual(element.display_none, env[element.style_display]);
    try std.testing.expectEqual(0, few.cap);
    try std.testing.expectEqual(3, alive[0]);
    var items: [4]AnyElement = @splat(one);
    var many: extern struct { at: usize, len: usize, rest: [6]usize = @splat(0), cap: usize } = .{ .at = @intFromPtr(&items), .len = 2, .cap = 4 };
    env[element.style_display] = 1;
    try std.testing.expect(hide(@intFromPtr(&env), @intFromPtr(&many)));
    try std.testing.expectEqual(0, many.len);
    try std.testing.expectEqual(1, alive[0]);
    // Not a display value: not the Style we think it is.
    env[element.style_display] = 0x80;
    many.len = 2;
    try std.testing.expect(!hide(@intFromPtr(&env), @intFromPtr(&many)));
    try std.testing.expectEqual(2, many.len);
}

/// Move the last child, which must be `data`, to the front.
fn toFront(children: usize, data: *anyopaque) void {
    const items, _ = childList(children) orelse return;
    const len = items.len;
    if (len == 0 or items[len - 1].data != data) {
        if (!prepend_failed) log.info("watch: children don't look as expected, appended instead of prepending", .{});
        prepend_failed = true;
        return;
    }
    const last = items[len - 1];
    var i = len - 1;
    while (i > 0) : (i -= 1) items[i] = items[i - 1];
    items[0] = last;
}

/// The Div's id, from author_id or element_id, if it looks like one.
fn readId(children: usize) ?[]const u8 {
    const inter = mem.read(usize, children -% interactivity_off) orelse return null;
    return readShared(inter +% author_id_off) orelse
        readShared(inter +% element_id_off +% 8) orelse
        readShared(inter +% element_id_off +% 0x10);
}

/// The Discord id a Div is for. The one written in its id comes first: the
/// number in the element_id can be a hash, and one hash in eight looks like a
/// Discord id.
fn ownKey(id: ?[]const u8, number: ?u64) ?u64 {
    if (id) |s| if (numberAtEnd(s)) |n| return n;
    if (id) |s| if (std.mem.eql(u8, s, hashed_id)) return null;
    const n = number orelse return null;
    return if (isSnowflake(n)) n else null;
}

test "an id in the name beats a hash that looks like one" {
    // A text channel's row on 2.0.101652.
    try std.testing.expectEqual(1582469034685759538, ownKey("channel-actions-1582469034685759538", 2196200089896870147).?);
    try std.testing.expectEqual(1582466799268528256, ownKey("sidebar-channel", 1582466799268528256).?);
    try std.testing.expectEqual(null, ownKey("sidebar-channel", 11836232271126238461));
    try std.testing.expectEqual(null, ownKey(null, null));
    try std.testing.expectEqual(null, ownKey("el", 1582466799268528256));
}

/// `channel-actions-<channel>`: rows of text channels have the id only there.
fn numberAtEnd(id: []const u8) ?u64 {
    const dash = std.mem.lastIndexOfScalar(u8, id, '-') orelse return null;
    if (id.len - dash < 17) return null;
    const n = std.fmt.parseInt(u64, id[dash + 1 ..], 10) catch return null;
    return if (isSnowflake(n)) n else null;
}

test numberAtEnd {
    try std.testing.expectEqual(1582469034685759538, numberAtEnd("channel-actions-1582469034685759538").?);
    try std.testing.expectEqual(null, numberAtEnd("emoji-tree-24"));
    try std.testing.expectEqual(null, numberAtEnd("dm-name-box"));
}

fn rawNumber(children: usize) ?u64 {
    const inter = mem.read(usize, children -% interactivity_off) orelse return null;
    const id = inter +% element_id_off;
    if (!mem.readable(id, 16) or @as(*const u8, @ptrFromInt(id)).* != numbered_tag) return null;
    return @as(*align(1) const u64, @ptrFromInt(id + 8)).*;
}

/// Ids count milliseconds since 2015 in the bits above 22, so real ones lie
/// between these (the upper one is 2032). Small numbers are list indices, and
/// some elements are numbered with hashes.
fn isSnowflake(n: u64) bool {
    return n > 1 << 50 and n < 1 << 61;
}

const guild_id = "channel-list-box";
/// In a DM's row: the avatar, numbered with the user. The row itself has the channel.
const dm_avatar_id = "dm-avatar";
/// A row that always has a number: a channel in the list.
const numbered_id = "sidebar-channel";
/// What elements without a name of their own are called. Their number is always a hash.
const hashed_id = "el";
const message_prefix = "chat-messages-";

fn note(id: []const u8, key: u64) void {
    if (std.mem.eql(u8, id, guild_id)) {
        current_guild = key;
    } else if (std.mem.startsWith(u8, id, message_prefix)) {
        // chat-messages-<channel>-<message>
        const rest = id[message_prefix.len..];
        const dash = std.mem.indexOfScalar(u8, rest, '-') orelse return;
        current_channel = std.fmt.parseInt(u64, rest[0..dash], 10) catch return;
    }
}

fn readShared(p: usize) ?[]const u8 {
    if (!mem.readable(p, 24)) return null;
    const tag = @as(*const u8, @ptrFromInt(p)).*;
    const s: []const u8 = switch (tag) {
        1...23 => @as([*]const u8, @ptrFromInt(p + 1))[0..tag],
        24, 25 => blk: {
            const ptr = @as(*align(1) const usize, @ptrFromInt(p + 8)).*;
            const len = @as(*align(1) const usize, @ptrFromInt(p + 16)).*;
            if (len == 0 or len > 128) return null;
            // Arc<str>: the text follows the two reference counts.
            const text = if (tag == 25) ptr +% 16 else ptr;
            if (!mem.readable(text, len)) return null;
            break :blk @as([*]const u8, @ptrFromInt(text))[0..len];
        },
        else => return null,
    };
    return if (looksLikeId(s)) s else null;
}

test "garbage where an id should be" {
    // An Arc<str> whose pointer is -1: crashed Discord once.
    var shared: [3]usize = .{ 25, std.math.maxInt(usize), 5 };
    try std.testing.expectEqual(null, readShared(@intFromPtr(&shared)));
    // The same one step earlier, and a children pointer too low to have
    // anything in front of it.
    interactivity_off = 8;
    author_id_off = 0x10;
    element_id_off = 0x20;
    defer {
        interactivity_off = 0;
        author_id_off = 0;
        element_id_off = 0;
    }
    var env: [2]usize = .{ std.math.maxInt(usize), 0 };
    try std.testing.expectEqual(null, readId(@intFromPtr(&env) + 8));
    try std.testing.expectEqual(null, rawNumber(@intFromPtr(&env) + 8));
    try std.testing.expectEqual(null, readId(1));
    try std.testing.expectEqual(null, rawNumber(1));
}

/// Ids are lowercase words joined by - or _; anything else is a misread.
fn looksLikeId(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isLower(s[0])) return false;
    for (s) |ch| switch (ch) {
        'a'...'z', '0'...'9', '-', '_' => {},
        else => return false,
    };
    return true;
}

test "selectors" {
    const a = comptime Selector.parse("#settings-footer-version > 0");
    try std.testing.expectEqual(2, a.steps.len);
    try std.testing.expectEqualStrings("settings-footer-version", a.steps[0].id);
    try std.testing.expectEqual(0, a.steps[1].index);
    const b = comptime Selector.parse("#account-row > #el");
    const frames = [_]Frame{
        .{ .id = "root", .index = 0 },
        .{ .id = "account-row", .index = 2 },
        .{ .id = "el", .index = 1 },
    };
    try std.testing.expect(matches(b, &frames));
    try std.testing.expect(!matches(b, frames[0..2]));
    try std.testing.expect(matches(a, &[_]Frame{ .{ .id = "settings-footer-version", .index = 0 }, .{ .id = null, .index = 0 } }));
    try std.testing.expect(!matches(a, &[_]Frame{ .{ .id = "settings-footer-version", .index = 0 }, .{ .id = "el", .index = 0 } }));
}

test "current channel from a message id" {
    note("chat-messages-1234567890123456789-1", 0);
    try std.testing.expectEqual(1234567890123456789, current_channel);
    note("chat-messages-document", 0);
    try std.testing.expectEqual(1234567890123456789, current_channel);
    note(guild_id, 77);
    try std.testing.expectEqual(77, current_guild);
}

test "ids" {
    try std.testing.expect(looksLikeId("settings-footer-version"));
    try std.testing.expect(looksLikeId("mana_text2"));
    try std.testing.expect(!looksLikeId("Settings"));
    try std.testing.expect(!looksLikeId("a b"));
}
