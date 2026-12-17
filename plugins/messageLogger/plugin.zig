// MessageLogger: deleted messages stay in the chat, marked red, and edited
// ones show what they said before.
//
// Ported from Vencord: src/plugins/messageLogger
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: rushii, V, AutumnVN, Nickyux, Kyuuhachi, sadan, f3tch
// Helicord port: bep
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// Not ported yet: deleted attachments, red text as a style, collapsing, the
// history window, ignoring chosen users, channels and servers, and the menu
// items that clear the log.
//
// How: the deletion's message id is changed to one that doesn't exist before
// Discord applies the event, so Discord finds nothing to delete. Messages go
// for real when Discord loads the channel again.
//
// Edits: Discord only sends the new text, so the old one has to come from an
// event we saw. Messages from before that have no history until their second
// edit.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "MessageLogger",
    .description = "Temporarily logs deleted and edited messages.",
    .authors = heli.authors(&.{ devs.rushii, devs.Ven, devs.AutumnVN, devs.Nickyux, devs.Kyuuhachi, devs.sadan, devs.f3tch, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Utility" }),
    .options = heli.options(&.{
        heli.boolOption("logDeletes", "Whether to log deleted messages", true),
        heli.boolOption("logEdits", "Whether to log edited messages", true),
        heli.boolOption("ignoreBots", "Whether to ignore messages by bots", true),
        heli.boolOption("ignoreSelf", "Whether to ignore messages by yourself", false),
    }),
    .events = heli.events(&.{ "MESSAGE_CREATE", "MESSAGE_UPDATE", "MESSAGE_DELETE", "MESSAGE_DELETE_BULK" }),
    .event = &event,
    .edit_event = &edit,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

/// The messages we kept, and whether they're marked. UI thread only.
var kept: std.AutoHashMapUnmanaged(u64, bool) = .empty;

/// The latest messages by one kind of author, oldest overwritten first.
/// Atomic because `edit` reads them on Discord's threads. A message from
/// before that, or before login, isn't known to be theirs and gets kept.
const Ignorable = struct {
    messages: [4096]std.atomic.Value(u64) = @splat(.init(0)),
    next: usize = 0,
    ignore: std.atomic.Value(bool),

    fn add(self: *Ignorable, message: u64) void {
        self.messages[self.next].store(message, .monotonic);
        self.next = (self.next + 1) % self.messages.len;
    }

    fn covers(self: *const Ignorable, message: u64) bool {
        if (!self.ignore.load(.monotonic)) return false;
        for (&self.messages) |*m| if (m.load(.monotonic) == message) return true;
        return false;
    }
};
var bots: Ignorable = .{ .ignore = .init(true) };
var mine: Ignorable = .{ .ignore = .init(false) };
var log_deletes: std.atomic.Value(bool) = .init(true);
/// UI thread only.
var log_edits = true;

fn keeps(message: u64) bool {
    return log_deletes.load(.monotonic) and !bots.covers(message) and !mine.covers(message);
}

fn event(raw: heli.ApiPtr, e: [*c]const heli.Event) callconv(.c) void {
    const api = heli.Api.of(raw);
    refresh(api);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (handle(arena.allocator(), e, api.currentUser()) catch false) api.redraw();
}

/// `edit` can't ask for options. Changes apply from the next event on, as a
/// deletion's own event comes here only after `edit`.
fn refresh(api: heli.Api) void {
    bots.ignore.store(api.optionBool("ignoreBots"), .monotonic);
    mine.ignore.store(api.optionBool("ignoreSelf"), .monotonic);
    log_deletes.store(api.optionBool("logDeletes"), .monotonic);
    log_edits = api.optionBool("logEdits");
}

fn handle(arena: std.mem.Allocator, e: [*c]const heli.Event, me: u64) !bool {
    if (heli.isEvent(e, "MESSAGE_CREATE")) {
        const m = heli.payload(Message, arena, e) orelse return false;
        if (m.author.bot) bots.add(heli.id(m.id));
        if (me != 0 and heli.id(m.author.id) == me) mine.add(heli.id(m.id));
        _ = try history.saw(heli.id(m.id), try readable(arena, m), false);
        return false;
    }
    if (heli.isEvent(e, "MESSAGE_UPDATE")) {
        // Also sent when a link's preview arrives, with the same text.
        const m = heli.payload(Message, arena, e) orelse return false;
        const ignored = (m.author.bot and bots.ignore.load(.monotonic)) or
            (me != 0 and heli.id(m.author.id) == me and mine.ignore.load(.monotonic));
        return history.saw(heli.id(m.id), try readable(arena, m), log_edits and !ignored);
    }
    const D = struct { id: ?[]const u8 = null, ids: []const []const u8 = &.{} };
    const d = heli.payload(D, arena, e) orelse return false;
    const before = kept.count();
    if (d.id) |s| try keep(s);
    for (d.ids) |s| try keep(s);
    return kept.count() != before;
}

const User = struct { id: []const u8, username: []const u8 = "", global_name: ?[]const u8 = null, bot: bool = false };
const Message = struct { id: []const u8, author: User, content: []const u8, mentions: []const User = &.{} };

/// The text with mentions as names and custom emoji as :name:. Other markup
/// stays as it was typed.
fn readable(arena: std.mem.Allocator, m: Message) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest = m.content;
    while (std.mem.indexOfScalar(u8, rest, '<')) |at| {
        try out.appendSlice(arena, rest[0..at]);
        rest = rest[at..];
        const end = std.mem.indexOfScalar(u8, rest, '>') orelse break;
        const tag = rest[1..end];
        if (std.mem.startsWith(u8, tag, "@") and tag.len > 1) {
            const who = heli.id(std.mem.trimStart(u8, tag[1..], "!"));
            const name = for (m.mentions) |u| {
                if (who != 0 and heli.id(u.id) == who) break u.global_name orelse u.username;
            } else null;
            if (name) |n| {
                try out.append(arena, '@');
                try out.appendSlice(arena, n);
            } else try out.appendSlice(arena, rest[0 .. end + 1]);
        } else if (std.mem.startsWith(u8, tag, ":") or std.mem.startsWith(u8, tag, "a:")) {
            const from = std.mem.indexOfScalar(u8, tag, ':').?;
            const to = std.mem.lastIndexOfScalar(u8, tag, ':').?;
            try out.appendSlice(arena, if (to > from) tag[from .. to + 1] else rest[0 .. end + 1]);
        } else {
            // Not one of ours: only the '<' is done, the rest may hold a tag.
            try out.append(arena, '<');
            rest = rest[1..];
            continue;
        }
        rest = rest[end + 1 ..];
    }
    try out.appendSlice(arena, rest);
    return out.items;
}

/// What messages say, and said before they were edited. UI thread only.
const History = struct {
    const Version = struct {
        text: []const u8,
        /// Where its lines start and end at `width`.
        lines: std.ArrayList([2]u32) = .empty,
        width: f32 = 0,
    };
    const Entry = struct { now: []const u8, before: std.ArrayList(Version) = .empty };

    messages: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    /// The ids in `messages`, oldest overwritten first.
    order: [4096]u64 = @splat(0),
    next: usize = 0,

    /// The message says `text` now. True if that added a version to show.
    fn saw(self: *History, message: u64, text: []const u8, log: bool) !bool {
        if (self.messages.getPtr(message)) |m| {
            if (std.mem.eql(u8, m.now, text)) return false;
            const now = try gpa.dupe(u8, text);
            errdefer gpa.free(now);
            // Nothing to show for a message that was only a picture.
            const shows = log and std.mem.trim(u8, m.now, " \n").len > 0;
            if (shows) try m.before.append(gpa, .{ .text = m.now }) else gpa.free(m.now);
            m.now = now;
            return shows;
        }
        const now = try gpa.dupe(u8, text);
        errdefer gpa.free(now);
        try self.messages.put(gpa, message, .{ .now = now });
        self.forget(self.order[self.next]);
        self.order[self.next] = message;
        self.next = (self.next + 1) % self.order.len;
        return false;
    }

    /// What it said before doesn't matter any more.
    fn forgetEdits(self: *History, message: u64) void {
        const m = self.messages.getPtr(message) orelse return;
        for (m.before.items) |*v| {
            gpa.free(v.text);
            v.lines.deinit(gpa);
        }
        m.before.clearRetainingCapacity();
    }

    fn forget(self: *History, message: u64) void {
        var m = (self.messages.fetchRemove(message) orelse return).value;
        gpa.free(m.now);
        for (m.before.items) |*v| {
            gpa.free(v.text);
            v.lines.deinit(gpa);
        }
        m.before.deinit(gpa);
    }
};
var history: History = .{};

/// Split into lines no wider than `width`, at spaces where it can. `measureText`
/// gives the width of a piece of text.
fn wrap(out: *std.ArrayList([2]u32), text: []const u8, width: f32, ctx: anytype) !void {
    out.clearRetainingCapacity();
    var line: usize = 0;
    while (line <= text.len) {
        const stop = std.mem.indexOfScalarPos(u8, text, line, '\n') orelse text.len;
        var from = line;
        while (true) {
            const end = fit(text[from..stop], width, ctx) + from;
            try out.append(gpa, .{ @intCast(from), @intCast(end) });
            from = end;
            while (from < stop and text[from] == ' ') from += 1;
            if (from >= stop) break;
        }
        line = stop + 1;
    }
}

fn fit(s: []const u8, width: f32, ctx: anytype) usize {
    if (ctx.measureText(s) <= width) return s.len;
    var end: usize = 0;
    while (std.mem.indexOfScalarPos(u8, s, end + 1, ' ')) |space| {
        if (ctx.measureText(s[0..space]) > width) break;
        end = space;
    }
    if (end > 0) return end;
    // One long word: as many whole characters as fit, at least one.
    while (end < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[end]) catch 1;
        const to = @min(end + n, s.len);
        if (end > 0 and ctx.measureText(s[0..to]) > width) break;
        end = to;
    }
    return end;
}

const text_size = 16; // as in the chat
const line_height = 22;

const Measurer = struct {
    api: heli.Api,

    fn measureText(self: Measurer, s: []const u8) f32 {
        var buf: [4096]u8 = undefined;
        return self.api.textWidth(terminated(&buf, s), text_size, 400);
    }
};

fn terminated(buf: []u8, s: []const u8) [:0]const u8 {
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return buf[0..n :0];
}

/// How wide a message's text can be. Only known once something was drawn
/// there, so the first frame after that changes has the wrong height.
var column: f32 = 600;

fn measureEdits(_: ?*anyopaque, raw: heli.ApiPtr, message: u64, width: [*c]f32, height: [*c]f32) callconv(.c) c_int {
    const m = history.messages.getPtr(message) orelse return 0;
    if (m.before.items.len == 0) return 0;
    var lines: usize = 0;
    for (m.before.items) |*v| {
        if (v.width != column) {
            wrap(&v.lines, v.text, column, Measurer{ .api = .of(raw) }) catch return 0;
            v.width = column;
        }
        lines += v.lines.items.len;
    }
    width.* = -1;
    height.* = @floatFromInt(lines * line_height);
    return 1;
}

fn drawEdits(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const wide = api.elementSize(self)[0];
    if (wide > 50 and @abs(wide - column) > 1) {
        column = wide;
        _ = api.setTimer(1, &again, null);
    }
    const m = history.messages.getPtr(api.elementKey(self)) orelse return;
    const color = api.themeColor(.offline);
    var y: f32 = 0;
    var buf: [4096]u8 = undefined;
    for (m.before.items) |*v| for (v.lines.items, 1..) |l, n| {
        const s = terminated(&buf, v.text[l[0]..l[1]]);
        api.textStyled(d, 0, y, s, color, text_size, 400);
        if (n == v.lines.items.len) {
            const x = api.textWidth(s, text_size, 400) + 4;
            if (x + api.textWidth(edited, 12, 400) <= wide) api.textStyled(d, x, y + 4, edited, color, 12, 400);
        }
        y += line_height;
    };
}

const edited = "(edited)";

fn again(_: ?*anyopaque, raw: heli.ApiPtr) callconv(.c) void {
    heli.Api.of(raw).redraw();
}

fn keep(s: []const u8) !void {
    if (keeps(heli.id(s))) try kept.put(gpa, heli.id(s), true);
}

fn edit(name: [*c]const u8, name_len: usize, json: [*c]u8, json_len: usize) callconv(.c) void {
    hide(name[0..name_len], json[0..json_len]);
}

/// Point a deletion at messages that don't exist.
fn hide(name: []const u8, json: []u8) void {
    if (std.mem.eql(u8, name, "MESSAGE_DELETE")) {
        const at = after(json, "\"id\":\"") orelse return;
        hideId(json[at..]);
    } else if (std.mem.eql(u8, name, "MESSAGE_DELETE_BULK")) {
        var at = after(json, "\"ids\":[") orelse return;
        while (at < json.len and json[at] != ']') : (at += 1) {
            if (json[at] != '"') continue;
            at += 1;
            hideId(json[at..]);
            at = std.mem.indexOfScalarPos(u8, json, at, '"') orelse return;
        }
    }
}

fn after(json: []const u8, key: []const u8) ?usize {
    return (std.mem.indexOf(u8, json, key) orelse return null) + key.len;
}

/// 1 and zeros: as long as the real id, valid, and far too old to exist.
fn hideId(json: []u8) void {
    const n = std.mem.indexOfScalar(u8, json, '"') orelse return;
    for (json[0..n]) |c| if (!std.ascii.isDigit(c)) return;
    if (n == 0 or !keeps(heli.id(json[0..n]))) return;
    @memset(json[0..n], '0');
    json[0] = '1';
}

fn measure(_: ?*anyopaque, _: heli.ApiPtr, message: u64, _: [*c]f32, _: [*c]f32) callconv(.c) c_int {
    return @intFromBool(kept.get(message) orelse false);
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const size = api.elementSize(self);
    const red = api.themeColor(.danger) & 0xffffff00;
    api.rect(d, 0, 0, size[0], size[1], red | 0x26, 0);
    api.rect(d, 0, 0, 3, size[1], red | 0xff, 0);
}

fn isKept(_: ?*anyopaque, _: heli.ApiPtr, message: u64) callconv(.c) c_int {
    return @intFromBool(kept.contains(message));
}

fn toggleMark(_: ?*anyopaque, raw: heli.ApiPtr, message: u64) callconv(.c) void {
    const marked = kept.getPtr(message) orelse return;
    marked.* = !marked.*;
    heli.Api.of(raw).redraw();
}

fn hasEdits(_: ?*anyopaque, _: heli.ApiPtr, message: u64) callconv(.c) c_int {
    const m = history.messages.getPtr(message) orelse return 0;
    return @intFromBool(m.before.items.len != 0);
}

fn removeHistory(_: ?*anyopaque, raw: heli.ApiPtr, message: u64) callconv(.c) void {
    history.forgetEdits(message);
    heli.Api.of(raw).redraw();
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    refresh(.of(raw));
    const desc: heli.ElementDesc = .{ .draw = &draw, .measure = &measure, .overlay = 1 };
    const edits: heli.ElementDesc = .{ .draw = &drawEdits, .measure = &measureEdits };
    const api = heli.Api.of(raw);
    _ = api.addMenuItem(.{ .menu = "message", .label = "Toggle Deleted Highlight", .shown = &isKept, .click = &toggleMark });
    _ = api.addMenuItem(.{ .menu = "message", .label = "Remove Message History", .shown = &hasEdits, .click = &removeHistory });
    // Either works without the other.
    const deleted = api.addElement("message", &desc);
    return if (api.addElement("message_text", &edits) != null or deleted != null) 0 else 1;
}

test "deletions point elsewhere" {
    var one = "{\"id\":\"1234567890123456789\",\"channel_id\":\"55\",\"guild_id\":\"66\"}".*;
    hide("MESSAGE_DELETE", &one);
    try std.testing.expectEqualStrings("{\"id\":\"1000000000000000000\",\"channel_id\":\"55\",\"guild_id\":\"66\"}", &one);
    // The other ids come first here.
    var other = "{\"guild_id\":\"66\",\"channel_id\":\"55\",\"id\":\"123\"}".*;
    hide("MESSAGE_DELETE", &other);
    try std.testing.expectEqualStrings("{\"guild_id\":\"66\",\"channel_id\":\"55\",\"id\":\"100\"}", &other);
    var bulk = "{\"ids\":[\"123\",\"456\"],\"channel_id\":\"55\"}".*;
    hide("MESSAGE_DELETE_BULK", &bulk);
    try std.testing.expectEqualStrings("{\"ids\":[\"100\",\"100\"],\"channel_id\":\"55\"}", &bulk);
}

test "bots are ignored" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const T = struct {
        fn ev(name: [*:0]const u8, json: [:0]const u8) heli.Event {
            return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
        }
    };
    const a = arena.allocator();
    _ = try handle(a, &T.ev("MESSAGE_CREATE", "{\"id\":\"777\",\"content\":\"x\",\"author\":{\"id\":\"1\",\"bot\":true}}"), 9);
    var json = "{\"id\":\"777\"}".*;
    hide("MESSAGE_DELETE", &json);
    try std.testing.expectEqualStrings("{\"id\":\"777\"}", &json);
    try std.testing.expect(!try handle(a, &T.ev("MESSAGE_DELETE", "{\"id\":\"777\"}"), 9));
    try std.testing.expect(try handle(a, &T.ev("MESSAGE_DELETE", "{\"id\":\"778\"}"), 9));
    try std.testing.expect(kept.contains(778));

    // Yours only with the option on.
    _ = try handle(a, &T.ev("MESSAGE_CREATE", "{\"id\":\"900\",\"content\":\"x\",\"author\":{\"id\":\"9\"}}"), 9);
    try std.testing.expect(keeps(900));
    mine.ignore.store(true, .monotonic);
    defer mine.ignore.store(false, .monotonic);
    try std.testing.expect(!keeps(900));
}

test "edits are logged" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const T = struct {
        fn ev(name: [*:0]const u8, json: [:0]const u8) heli.Event {
            return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
        }
    };
    const author = ",\"author\":{\"id\":\"2\"}}";
    _ = try handle(a, &T.ev("MESSAGE_CREATE", "{\"id\":\"50\",\"content\":\"one\"" ++ author), 9);
    // A link preview arriving isn't an edit.
    try std.testing.expect(!try handle(a, &T.ev("MESSAGE_UPDATE", "{\"id\":\"50\",\"content\":\"one\"" ++ author), 9));
    try std.testing.expect(try handle(a, &T.ev("MESSAGE_UPDATE", "{\"id\":\"50\",\"content\":\"two\"" ++ author), 9));
    const m = history.messages.getPtr(50).?;
    try std.testing.expectEqual(1, m.before.items.len);
    try std.testing.expectEqualStrings("one", m.before.items[0].text);
    try std.testing.expectEqualStrings("two", m.now);
    // With logging off the text is still followed.
    log_edits = false;
    defer log_edits = true;
    try std.testing.expect(!try handle(a, &T.ev("MESSAGE_UPDATE", "{\"id\":\"50\",\"content\":\"three\"" ++ author), 9));
    try std.testing.expectEqual(1, m.before.items.len);
    try std.testing.expectEqualStrings("three", m.now);
    history.forget(50);
    try std.testing.expectEqual(null, history.messages.getPtr(50));
}

test "mentions and emoji are readable" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const m: Message = .{
        .id = "1",
        .author = .{ .id = "2" },
        .content = "a < b <@3> <@!4> <@5> <:wave:99> <a:spin:98> <#7> <",
        .mentions = &.{ .{ .id = "3", .username = "three" }, .{ .id = "4", .username = "x", .global_name = "Four" } },
    };
    try std.testing.expectEqualStrings("a < b @three @Four <@5> :wave: :spin: <#7> <", try readable(arena.allocator(), m));
}

test "wrapping" {
    const Mono = struct {
        fn measureText(_: @This(), s: []const u8) f32 {
            return @floatFromInt(std.unicode.utf8CountCodepoints(s) catch unreachable);
        }
    };
    var lines: std.ArrayList([2]u32) = .empty;
    defer lines.deinit(gpa);
    const text = "one two three\n\n\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}";
    try wrap(&lines, text, 8, Mono{});
    const want = [_][]const u8{ "one two", "three", "", "\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}", "\u{e9}" };
    try std.testing.expectEqual(want.len, lines.items.len);
    for (want, lines.items) |w, l| try std.testing.expectEqualStrings(w, text[l[0]..l[1]]);
}
