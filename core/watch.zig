//! The element watcher (docs/design.md, "Element watcher"): find Divs by id as
//! GPUI lays them out and add our elements to them. Port of
//! tools/live/dom-watch.js.
//!
//! One hook, on the closure inside Div::request_layout. It runs once per Div
//! per layout, before the Div's children are laid out, with &mut Div.children
//! at env+0x280. Children are laid out from inside it, so a stack pushed on
//! enter and popped on leave gives each Div's ancestry.
//!
//! A Div's id is its aria author_id, else the string in its element_id
//! (leyline components such as Button set only that). Selectors so far:
//! `#id` and `#id > N`, the Nth Div child of #id.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");
const rust = @import("rust.zig");
const element = @import("element.zig");

pub const Selector = struct {
    id: []const u8,
    /// Index among the Div children of #id, or null for #id itself.
    child: ?u32 = null,

    /// `#id` or `#id > N`, checked at compile time.
    pub fn parse(comptime text: []const u8) Selector {
        comptime {
            const t = std.mem.trim(u8, text, " ");
            if (t.len < 2 or t[0] != '#') @compileError("selector \"" ++ text ++ "\": use #id or #id > N");
            if (std.mem.indexOfScalar(u8, t, '>')) |gt| {
                const id = std.mem.trim(u8, t[1..gt], " ");
                const n = std.fmt.parseInt(u32, std.mem.trim(u8, t[gt + 1 ..], " "), 10) catch
                    @compileError("selector \"" ++ text ++ "\": N must be a number");
                return .{ .id = id, .child = n };
            }
            return .{ .id = t[1..] };
        }
    }
};

/// What to add where.
pub const Rule = struct {
    selector: Selector,
    add: union(enum) {
        /// Discord's small text, through its own builder.
        text: []const u8,
        /// One of our elements (element.zig).
        element: AnyElement,
    },
    /// Off: the rule adds nothing (the Woycord page's toggles).
    enabled: bool = true,
    /// Matches since start, for the log.
    hits: u64 = 0,
};

/// Offsets and functions, resolved from the build file at init.
var children_off: usize = 0; // env -> &mut Div.children
var interactivity_off: usize = 0; // below &children
var author_id_off: usize = 0;
var element_id_off: usize = 0;
var text_small: *const fn (*Text, *rust.String) callconv(.c) *Text = undefined;
var into_any: *const fn (*AnyElement, *Text, *const anyopaque) callconv(.c) *AnyElement = undefined;
var push_child: *const fn (*anyopaque, *AnyElement) callconv(.c) void = undefined;
var location: *const anyopaque = undefined;

var rules: []Rule = &.{};

const Text = extern struct { bytes: [0x310]u8 align(16) };
const AnyElement = element.AnyElement;


const Frame = struct {
    id: ?[]const u8,
    div_children: u32 = 0,
};

/// Layout runs on Discord's UI thread; per thread anyway, so another thread
/// laying out can't corrupt the stack.
threadlocal var stack: [256]Frame = undefined;
threadlocal var depth: usize = 0;
/// Calls that went past the stack's size, so leave() stays balanced.
threadlocal var overflow: usize = 0;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, the_rules: []Rule) hook.Error!void {
    children_off = b.gpui.div_layout_env_children.value;
    interactivity_off = b.gpui.div_interactivity.value;
    author_id_off = b.gpui.author_id.value;
    element_id_off = b.gpui.element_id.value;
    text_small = @ptrFromInt(at(b.leyline.text_small.va));
    into_any = @ptrFromInt(at(b.leyline.into_any_element.va));
    push_child = @ptrFromInt(at(b.gpui.div_children_push.va));
    location = @ptrFromInt(at(b.gpui.track_caller_location.va));
    rules = the_rules;
    try hook.attach(at(b.gpui.div_layout_closure.va), Hooks);
}

/// Div layouts since start. Layout only runs while GPUI draws a frame, so
/// when this changes a frame has been drawn: elements use it to tell whether
/// what they painted is still on screen.
pub var layouts: u64 = 0;

const Hooks = struct {
    pub fn enter(c: hook.Context) void {
        layouts +%= 1;
        if (depth == 0) mem.forget();
        if (depth == stack.len) {
            overflow += 1;
            return;
        }
        const env = c.arg(0);
        const children = mem.read(usize, env + children_off) orelse 0;
        const id = if (children != 0) readId(children) else null;

        const parent: ?*Frame = if (depth > 0) &stack[depth - 1] else null;
        const index: u32 = if (parent) |p| blk: {
            defer p.div_children += 1;
            break :blk p.div_children;
        } else 0;
        stack[depth] = .{ .id = id };
        depth += 1;

        if (children == 0) return;
        for (rules) |*r| {
            if (!r.enabled or !matches(r.selector, id, parent, index)) continue;
            append(children, r);
        }
    }

    pub fn leave(_: hook.Context) void {
        if (overflow > 0) {
            overflow -= 1;
            return;
        }
        if (depth > 0) depth -= 1;
    }
};

fn matches(s: Selector, id: ?[]const u8, parent: ?*Frame, index: u32) bool {
    if (s.child) |n| {
        const p = parent orelse return false;
        const pid = p.id orelse return false;
        return index == n and std.mem.eql(u8, pid, s.id);
    }
    const own = id orelse return false;
    return std.mem.eql(u8, own, s.id);
}

fn append(children: usize, r: *Rule) void {
    switch (r.add) {
        .text => |t| {
            var s = rust.String.borrowed(t);
            var text: Text = undefined;
            var any: AnyElement = undefined;
            _ = text_small(&text, &s);
            _ = into_any(&any, &text, location);
            push_child(@ptrFromInt(children), &any);
        },
        .element => |e| {
            var any = e;
            push_child(@ptrFromInt(children), &any);
        },
    }
    r.hits += 1;
    if (r.hits == 1) log.info("watch: first match for #{s}{s}, added a {t}", .{ r.selector.id, if (r.selector.child != null) " > N" else "", r.add });
}

/// The Div's id, from author_id or element_id, if it looks like one.
fn readId(children: usize) ?[]const u8 {
    const inter = mem.read(usize, children - interactivity_off) orelse return null;
    return readShared(inter + author_id_off) orelse
        readShared(inter + element_id_off + 8) orelse
        readShared(inter + element_id_off + 0x10);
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
            const text = if (tag == 25) ptr + 16 else ptr;
            if (!mem.readable(text, len)) return null;
            break :blk @as([*]const u8, @ptrFromInt(text))[0..len];
        },
        else => return null,
    };
    return if (looksLikeId(s)) s else null;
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
    try std.testing.expectEqualStrings("settings-footer-version", a.id);
    try std.testing.expectEqual(@as(?u32, 0), a.child);
    const b = comptime Selector.parse("#chat-composer");
    try std.testing.expectEqual(@as(?u32, null), b.child);
}

test "ids" {
    try std.testing.expect(looksLikeId("settings-footer-version"));
    try std.testing.expect(looksLikeId("mana_text2"));
    try std.testing.expect(!looksLikeId("Settings"));
    try std.testing.expect(!looksLikeId("a b"));
}
