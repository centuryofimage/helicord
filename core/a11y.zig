//! Phoenix's element tree, as seen through accessibility.
//!
//! GPUI reports every element that has an ID and a role to AccessKit. Each
//! frame it builds an `accesskit::TreeUpdate` and hands it to the Windows
//! adapter. We read that update and keep our own copy of the tree, so plugins
//! can find elements by Discord's IDs (`#chat-composer`, `#rail-guild`, ...)
//! and watch them change, the way a DOM observer would.
//!
//! The extern structs mirror accesskit 0.25.2 compiled by Phoenix's rustc.
//! Layouts come from `lab/layout.sh` and were checked against live memory
//! (tools/live/find-tree-update.js). If Phoenix updates accesskit or its
//! compiler, re-measure before trusting these.

const std = @import("std");
const roles = @import("accesskit_roles.zig");

/// Rust's `Vec<T>` (and `String` as `Vec<u8>`): capacity, pointer, length.
pub fn Vec(comptime T: type) type {
    return extern struct {
        cap: usize,
        ptr: ?[*]const T,
        len: usize,

        pub fn items(v: @This()) []const T {
            const p = v.ptr orelse return &.{};
            return p[0..v.len];
        }
    };
}

pub const NodeId = u64;

/// `accesskit::PropertyValue`: a one-byte tag, payload at +8. Tags follow the
/// enum's declaration order.
pub const PropertyValue = extern struct {
    tag: u8,
    _pad: [7]u8,
    payload: [32]u8 align(8),

    pub const Tag = enum(u8) {
        none = 0,
        node_id_vec = 1,
        node_id = 2,
        string = 3,
        rect = 25,
        _,
    };

    fn as(v: *const PropertyValue, comptime T: type) *const T {
        return @ptrCast(@alignCast(&v.payload));
    }
};

/// `accesskit::PropertyId` values we read. `unset` marks an empty slot in
/// `Node.indices`.
pub const Property = enum(u8) {
    children = 0,
    label = 15,
    description = 16,
    value = 17,
    author_id = 19,
    class_name = 20,
    placeholder = 27,
    tooltip = 30,
    bounds = 83,
    unset = 87,
};

pub const Rect = extern struct { x0: f64, y0: f64, x1: f64, y1: f64 };

/// `accesskit::Node`: a property table plus flags and role.
pub const Node = extern struct {
    values: Vec(PropertyValue),
    indices: [87]u8,
    _pad: u8,
    actions: u32,
    child_actions: u32,
    flags: u32,
    role: u8,
    _pad2: [3]u8,

    fn get(n: *const Node, prop: Property) ?*const PropertyValue {
        const i = n.indices[@intFromEnum(prop)];
        if (i == @intFromEnum(Property.unset)) return null;
        const values = n.values.items();
        if (i >= values.len) return null;
        return &values[i];
    }

    pub fn string(n: *const Node, prop: Property) ?[]const u8 {
        const v = n.get(prop) orelse return null;
        if (v.tag != @intFromEnum(PropertyValue.Tag.string)) return null;
        return v.as(Vec(u8)).items();
    }

    pub fn children(n: *const Node) []const NodeId {
        const v = n.get(.children) orelse return &.{};
        if (v.tag != @intFromEnum(PropertyValue.Tag.node_id_vec)) return &.{};
        return v.as(Vec(NodeId)).items();
    }

    pub fn bounds(n: *const Node) ?Rect {
        const v = n.get(.bounds) orelse return null;
        if (v.tag != @intFromEnum(PropertyValue.Tag.rect)) return null;
        return v.as(Rect).*;
    }
};

/// One element of `TreeUpdate.nodes`: `(NodeId, Node)`, id first (live-checked).
pub const Entry = extern struct {
    id: NodeId,
    node: Node,
};

/// `accesskit::TreeUpdate`. `tree` is `Option<TreeInfo>`, and `TreeInfo` is
/// `{ root, toolkit_name: Option<String>, toolkit_version: Option<String> }`,
/// stored as toolkit_name, toolkit_version, root.
pub const TreeUpdate = extern struct {
    nodes: Vec(Entry),
    tree: [6]u64,
    tree_root: NodeId,
    tree_id: [16]u8,
    focus: NodeId,

    /// The root, when this update carries tree info. Phoenix's rustc puts
    /// niches below the valid range: in the first word (toolkit_name's
    /// capacity) `Option<String>::None` is -1 and `Option<TreeInfo>::None` is
    /// -2 (lab: `accesskit_tree_is_none`). GPUI's root is always 0.
    pub fn root(u: *const TreeUpdate) ?NodeId {
        if (u.tree[0] == 0xffff_ffff_ffff_fffe) return null;
        return u.tree_root;
    }
};

comptime {
    std.debug.assert(@sizeOf(PropertyValue) == 40);
    std.debug.assert(@sizeOf(Node) == 128);
    std.debug.assert(@offsetOf(Node, "indices") == 0x18);
    std.debug.assert(@offsetOf(Node, "role") == 0x7c);
    std.debug.assert(@sizeOf(Entry) == 136);
    std.debug.assert(@sizeOf(TreeUpdate) == 104);
    std.debug.assert(@offsetOf(TreeUpdate, "focus") == 96);
}

pub fn roleName(role: u8) []const u8 {
    return if (role < roles.names.len) roles.names[role] else "?";
}

/// Our copy of one element, owning its strings.
pub const Element = struct {
    role: u8,
    author_id: ?[]u8,
    label: ?[]u8,
    children: []NodeId,
    bounds: ?Rect,

    fn deinit(e: *Element, gpa: std.mem.Allocator) void {
        if (e.author_id) |s| gpa.free(s);
        if (e.label) |s| gpa.free(s);
        gpa.free(e.children);
    }
};

/// The element tree, updated from each frame's TreeUpdate.
pub const Tree = struct {
    elements: std.AutoHashMapUnmanaged(NodeId, Element) = .empty,
    root: ?NodeId = null,
    focus: NodeId = 0,
    updates: u64 = 0,

    pub fn deinit(t: *Tree, gpa: std.mem.Allocator) void {
        var it = t.elements.valueIterator();
        while (it.next()) |e| e.deinit(gpa);
        t.elements.deinit(gpa);
    }

    /// Apply one TreeUpdate. Updates carry changed nodes only, so nodes not
    /// mentioned keep their previous state; `prune` drops unreachable ones.
    pub fn apply(t: *Tree, gpa: std.mem.Allocator, u: *const TreeUpdate) !void {
        if (u.root()) |r| t.root = r;
        t.focus = u.focus;
        t.updates += 1;
        for (u.nodes.items()) |*entry| {
            const n = &entry.node;
            var e: Element = .{
                .role = n.role,
                .author_id = if (n.string(.author_id)) |s| try gpa.dupe(u8, s) else null,
                .label = if (n.string(.label)) |s| try gpa.dupe(u8, s) else null,
                .children = try gpa.dupe(NodeId, n.children()),
                .bounds = n.bounds(),
            };
            errdefer e.deinit(gpa);
            const gop = try t.elements.getOrPut(gpa, entry.id);
            if (gop.found_existing) gop.value_ptr.deinit(gpa);
            gop.value_ptr.* = e;
        }
    }

    /// Drop elements that can no longer be reached from the root.
    pub fn prune(t: *Tree, gpa: std.mem.Allocator) !void {
        const root = t.root orelse return;
        var seen: std.AutoHashMapUnmanaged(NodeId, void) = .empty;
        defer seen.deinit(gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(gpa);
        try stack.append(gpa, root);
        while (stack.pop()) |id| {
            if ((try seen.getOrPut(gpa, id)).found_existing) continue;
            const e = t.elements.get(id) orelse continue;
            try stack.appendSlice(gpa, e.children);
        }
        var dead: std.ArrayList(NodeId) = .empty;
        defer dead.deinit(gpa);
        var it = t.elements.keyIterator();
        while (it.next()) |id| if (!seen.contains(id.*)) try dead.append(gpa, id.*);
        for (dead.items) |id| {
            var kv = t.elements.fetchRemove(id).?;
            kv.value.deinit(gpa);
        }
    }

    /// Indented text dump from the root, one element per line:
    /// `Role #author-id "label"`. Labels are cut at 60 bytes.
    pub fn dump(t: *const Tree, w: *std.Io.Writer) !void {
        const root = t.root orelse return w.writeAll("(no root yet)\n");
        try t.dumpNode(w, root, 0);
    }

    fn dumpNode(t: *const Tree, w: *std.Io.Writer, id: NodeId, depth: usize) !void {
        if (depth > 64) return;
        const e = t.elements.get(id) orelse return;
        try w.splatByteAll(' ', depth * 2);
        try w.writeAll(roleName(e.role));
        if (e.author_id) |a| try w.print(" #{s}", .{a});
        if (e.label) |l| try w.print(" \"{s}\"", .{l[0..@min(l.len, 60)]});
        try w.writeByte('\n');
        for (e.children) |c| try t.dumpNode(w, c, depth + 1);
    }

    /// First element whose author id equals `author_id`, depth first from the root.
    pub fn findByAuthorId(t: *const Tree, author_id: []const u8) ?NodeId {
        var it = t.elements.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.author_id) |a| if (std.mem.eql(u8, a, author_id)) return kv.key_ptr.*;
        }
        return null;
    }
};

// --- tests: build a TreeUpdate in memory the way Rust lays it out ---

fn rustString(s: []const u8) Vec(u8) {
    return .{ .cap = s.len, .ptr = s.ptr, .len = s.len };
}

fn testNode(values: []const PropertyValue, props: []const Property, role: u8) Node {
    var n = std.mem.zeroes(Node);
    n.values = .{ .cap = values.len, .ptr = values.ptr, .len = values.len };
    @memset(&n.indices, @intFromEnum(Property.unset));
    for (props, 0..) |p, i| n.indices[@intFromEnum(p)] = @intCast(i);
    n.role = role;
    return n;
}

fn stringValue(s: []const u8) PropertyValue {
    var v = std.mem.zeroes(PropertyValue);
    v.tag = @intFromEnum(PropertyValue.Tag.string);
    @as(*Vec(u8), @ptrCast(@alignCast(&v.payload))).* = rustString(s);
    return v;
}

fn childrenValue(ids: []const NodeId) PropertyValue {
    var v = std.mem.zeroes(PropertyValue);
    v.tag = @intFromEnum(PropertyValue.Tag.node_id_vec);
    @as(*Vec(NodeId), @ptrCast(@alignCast(&v.payload))).* = .{ .cap = ids.len, .ptr = ids.ptr, .len = ids.len };
    return v;
}

test "apply, find and dump" {
    const gpa = std.testing.allocator;
    const kids = [_]NodeId{2};
    const root_values = [_]PropertyValue{ childrenValue(&kids), stringValue("Discord") };
    const child_values = [_]PropertyValue{ stringValue("chat-composer"), stringValue("Message #general") };
    const entries = [_]Entry{
        .{ .id = 1, .node = testNode(&root_values, &.{ .children, .label }, 0) },
        .{ .id = 2, .node = testNode(&child_values, &.{ .author_id, .label }, 0) },
    };
    var update = std.mem.zeroes(TreeUpdate);
    update.nodes = .{ .cap = entries.len, .ptr = &entries, .len = entries.len };
    update.tree_root = 1;
    update.focus = 2;

    var tree: Tree = .{};
    defer tree.deinit(gpa);
    try tree.apply(gpa, &update);
    try tree.prune(gpa);

    try std.testing.expectEqual(@as(?NodeId, 2), tree.findByAuthorId("chat-composer"));
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try tree.dump(&w);
    try std.testing.expectEqualStrings(
        "Unknown \"Discord\"\n  Unknown #chat-composer \"Message #general\"\n",
        w.buffered(),
    );
}
