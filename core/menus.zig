//! Plugins' items in Discord's context menus.
//!
//! A menu's rows are Divs called `cm<n>-root-<item>`, where n counts menus.
//! They only exist once their parent is laid out, too late to add to it, so a
//! menu is recognized by its first row and gets our items from the next frame
//! on, by the number of that parent.
//!
//! What the menu is for isn't in it. But when it first shows up, GPUI's hit
//! test is still from the frame without it: so invisible elements over the
//! things that have menus say what was under the cursor.

const std = @import("std");
const os = @import("os");
const thread = @import("thread.zig");
const ui_thread = @import("ui_thread.zig");
const watch = @import("watch.zig");
const slots = @import("slots.zig");
const theme = @import("ui/theme.zig");
const element = @import("ui/element.zig");
const input = @import("ui/input.zig");
const ui_text = @import("ui/text.zig");

const Ui = thread.Ui;

pub const Kind = enum { message, channel, user };

pub const Item = struct {
    kind: Kind,
    label: []const u8,
    /// SVG, or empty.
    icon: []const u8,
    danger: bool = false,
    /// For `shown` and `click`.
    ctx: usize,
    shown: *const fn (on_ui: Ui, ctx: usize, key: u64) bool,
    click: *const fn (on_ui: Ui, ctx: usize, key: u64) void,
};

var items: [32]Item = undefined;
var item_count: usize = 0;

/// From a plugin's start. False if there's no room or no such place.
pub fn add(on_ui: Ui, item: Item) bool {
    if (item_count == items.len) return false;
    if (!covered[@backingInt(item.kind)]) {
        const slot = slots.get(switch (item.kind) {
            .message => "message",
            .channel => "channel",
            .user => "member_name",
        }) orelse return false;
        _ = watch.add(on_ui, .{ .selector = slot.selector, .add = .{ .keyed = .{ .ctx = @backingInt(item.kind), .make = &makeCover } } }) orelse return false;
        // A text channel's row has its id only in the buttons at its end.
        if (item.kind == .channel) if (slots.get("text_channel_row")) |s| {
            _ = watch.add(on_ui, .{ .selector = s.selector, .add = .{ .keyed = .{ .ctx = @as(usize, @backingInt(item.kind)) | holder, .make = &makeCover } } });
        };
        covered[@backingInt(item.kind)] = true;
    }
    if (item_count == 0) {
        watch.onMenu(on_ui, .{ .row = &sawRow, .fill = &fill, .expected = &expected });
        input.listen(.{ .mouse = &mouse, .press = &press });
    }
    items[item_count] = item;
    item_count += 1;
    return true;
}

// ---- What was clicked ------------------------------------------------------

const Target = struct { kind: Kind, key: u64 };

var covered: [3]bool = @splat(false);

/// In a cover's ctx: it only holds the key of the row it's in.
const holder = 0x10;

const Cover = struct {
    base: element.Base = .{},
    /// The key is 0 when the row doesn't have one, as text channels' rows.
    target: Target,
    holder: bool,
    hitbox: u64 = 0,

    pub fn size(_: *Cover) [2]f32 {
        return .{ 0, 0 };
    }
    pub fn overlay(_: *Cover) bool {
        return true;
    }
    pub fn prepared(c: *Cover, window: *anyopaque) void {
        if (c.holder) return;
        const b = c.base.bounds;
        c.hitbox = input.insertHitbox(window, .{ b.x, b.y, b.w, b.h });
    }
    pub fn draw(_: *Cover, _: *element.Painter) void {}
};

/// Like the plugins' elements: far more than a frame can show, since cached
/// views keep theirs for longer.
var covers: [2048]Cover = undefined;
var covers_used: usize = 0;
var next_cover: usize = 0;

fn makeCover(_: Ui, ctx: usize, key: u64) ?element.AnyElement {
    const is_holder = ctx & holder != 0;
    if (key == 0 and (is_holder or ctx != @backingInt(Kind.channel))) return null;
    const c = &covers[next_cover];
    next_cover = (next_cover + 1) % covers.len;
    covers_used = @max(covers_used, next_cover, @intFromBool(next_cover == 0) * covers.len);
    const kind: Kind = @fromBackingInt(@as(@typeInfo(Kind).@"enum".tag_type, @intCast(ctx & ~@as(usize, holder))));
    c.* = .{ .target = .{ .kind = kind, .key = key }, .holder = is_holder };
    return element.any(Cover, c);
}

/// The newest first: older ones may be from frames before, with bounds that
/// have moved since.
fn newest(i: usize) *Cover {
    return &covers[(next_cover + covers.len - 1 - i) % covers.len];
}

fn underCursor() ?Target {
    const ids = input.hoveredIds();
    const row = for (0..covers_used) |i| {
        const c = newest(i);
        if (c.hitbox != 0 and std.mem.indexOfScalar(u64, ids, c.hitbox) != null) break c;
    } else return null;
    if (row.target.key != 0) return row.target;
    const r = row.base.bounds;
    for (0..covers_used) |i| {
        const c = newest(i);
        const b = c.base.bounds;
        const middle = b.y + b.h / 2;
        // The buttons can be past the row's right end, in a wider Div around it.
        if (c.holder and c.target.kind == row.target.kind and middle >= r.y and middle < r.y + r.h and b.x >= r.x) return c.target;
    }
    return null;
}

// ---- The menu --------------------------------------------------------------

const Open = struct {
    /// n in `cm<n>`.
    number: u64,
    /// The rows' parent, by the number in its element_id.
    parent: u64,
    target: ?Target,
    /// A message's own menu, not its author's or a picture's.
    about_message: bool = false,
};
var open: ?Open = null;

/// Menus open right after a right click.
fn expected(_: Ui) bool {
    return input.other_pressed != 0 and os.now() -% input.other_pressed < 300;
}

/// A row of a menu is being laid out, or about to be.
fn sawRow(on_ui: Ui, number: u64, item: []const u8, parent: u64) void {
    if (open == null or open.?.number != number) {
        open = .{ .number = number, .parent = parent, .target = underCursor() };
        input.other_pressed = 0;
        _ = ui_thread.after(on_ui, 1, 0, null, &again);
    }
    const o = &open.?;
    o.parent = parent;
    if (std.mem.eql(u8, item, "mark-unread") or std.mem.eql(u8, item, "copy-link")) o.about_message = true;
}

fn again(on_ui: Ui, _: usize, _: ?*anyopaque) void {
    input.refreshNow(on_ui);
}

/// The Div with this number is being laid out: called for each of our rows to
/// put in it until there are no more.
fn fill(on_ui: Ui, parent: u64, i: usize) ?element.AnyElement {
    const o = open orelse return null;
    const target = o.target orelse return null;
    if (o.parent != parent or (target.kind == .message and !o.about_message)) return null;
    if (i == 0) {
        row_count = 0;
        for (items[0..item_count]) |*item| {
            if (row_count + 1 >= rows[0].len or item.kind != target.kind or !item.shown(on_ui, item.ctx, target.key)) continue;
            // The last frame's rows are still GPUI's.
            if (row_count == 0) {
                generation = (generation + 1) % rows.len;
                rows[generation][0] = .{ .item = null, .key = 0 };
                row_count = 1;
            }
            rows[generation][row_count] = .{ .item = item, .key = target.key };
            row_count += 1;
        }
    }
    return if (i < row_count) element.any(Row, &rows[generation][i]) else null;
}

const Row = struct {
    base: element.Base = .{},
    /// Null for the line above ours.
    item: ?*const Item,
    key: u64,
    hitbox: u64 = 0,

    const height = 36;
    /// Like Discord's lines between groups.
    const divider: u32 = 0xffffff1f;
    const white: u32 = 0xffffffff;
    const line_height = 17;

    pub fn size(r: *Row) [2]f32 {
        return .{ -1, if (r.item == null) line_height else height };
    }

    pub fn prepared(r: *Row, window: *anyopaque) void {
        const b = r.base.bounds;
        if (r.item != null) r.hitbox = input.insertHitbox(window, .{ b.x, b.y, b.w, b.h });
    }

    pub fn draw(r: *Row, p: *element.Painter) void {
        const w = r.base.bounds.w;
        const item = r.item orelse return p.rect(8, line_height / 2, w - 16, 1, theme.hsla(divider), 0);
        const hovered = input.hovered(r.hitbox);
        // Discord's red rows turn white on red when hovered.
        if (hovered) p.rect(0, 0, w, height, theme.hsla(if (item.danger) theme.danger else theme.hover_bg), 4);
        const color = theme.hsla(if (item.danger and !hovered) theme.danger else if (item.danger) white else theme.icon_hover);
        if (item.icon.len != 0) p.svg(9, (height - 18) / 2, 18, 18, item.icon, color);
        // Where Discord's labels start, with an icon and without, so that ours
        // line up with theirs.
        ui_text.menu.draw(p, if (item.icon.len != 0) 36 else 8, (height - 18) / 2, item.label, color);
    }
};

/// Rows of the last few frames: GPUI paints the ones it was last given.
var rows: [8][items.len + 1]Row = undefined;
var generation: usize = 0;
var row_count: usize = 0;

fn underMouse() ?*Row {
    if (open == null or row_count == 0) return null;
    const ids = input.hoveredIds();
    for (&rows) |*g| for (g) |*r| {
        if (r.hitbox != 0 and std.mem.indexOfScalar(u64, ids, r.hitbox) != null) return r;
    };
    return null;
}

var over: ?*const Item = null;
var pressed: ?struct { item: *const Item, key: u64 } = null;

/// Before Discord gets it. A press on one of our rows is ours; Discord gets
/// one just beside the menu instead, which closes it as a click anywhere
/// outside does.
fn press(_: Ui) ?[2]f32 {
    const r = underMouse() orelse return null;
    pressed = .{ .item = r.item.?, .key = r.key };
    const b = r.base.bounds;
    const left = b.x - menu_padding - 4;
    return .{ if (left > 0) left else b.x + b.w + menu_padding + 4, b.y + b.h / 2 };
}

/// Between the menu's edge and its rows.
const menu_padding = 9;

fn mouse(on_ui: Ui, kind: input.Kind, _: [2]f32) bool {
    if (kind == .down) if (pressed) |p| {
        pressed = null;
        open = null;
        row_count = 0;
        over = null;
        p.item.click(on_ui, p.item.ctx, p.key);
        return true;
    };
    const now: ?*const Item = if (underMouse()) |r| r.item else null;
    defer over = now;
    return now != over;
}
