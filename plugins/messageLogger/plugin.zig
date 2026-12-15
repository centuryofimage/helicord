// MessageLogger: deleted messages stay in the chat, marked red.
//
// Ported from Vencord: src/plugins/messageLogger
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: rushii, V, AutumnVN, Nickyux, Kyuuhachi, sadan, f3tch
// Woycord port: bep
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
// Not ported yet: edited messages, deleted attachments, red text as a style,
// collapsing, ignoring chosen users, channels and servers, and the
// menu items that clear the log.
//
// How: the deletion's message id is changed to one that doesn't exist before
// Discord applies the event, so Discord finds nothing to delete. Messages go
// for real when Discord loads the channel again.

const std = @import("std");
const woy = @import("woycord");
const devs = @import("devs");

pub const plugin: woy.Plugin = .{
    .api_version = woy.api_version,
    .name = "MessageLogger",
    .description = "Temporarily logs deleted messages: they stay in the chat, marked red.",
    .authors = woy.authors(&.{ devs.rushii, devs.Ven, devs.AutumnVN, devs.Nickyux, devs.Kyuuhachi, devs.sadan, devs.f3tch, devs.bep }),
    .tags = woy.tags(&.{ "Chat", "Utility" }),
    .options = woy.options(&.{
        woy.boolOption("ignoreBots", "Whether to ignore messages by bots", true),
        woy.boolOption("ignoreSelf", "Whether to ignore messages by yourself", false),
    }),
    .events = woy.events(&.{ "MESSAGE_CREATE", "MESSAGE_DELETE", "MESSAGE_DELETE_BULK" }),
    .event = &event,
    .edit_event = &edit,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

/// The messages we kept. UI thread only.
var kept: std.AutoHashMapUnmanaged(u64, void) = .empty;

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

fn keeps(message: u64) bool {
    return !bots.covers(message) and !mine.covers(message);
}

fn event(raw: woy.ApiPtr, e: [*c]const woy.Event) callconv(.c) void {
    const api = woy.Api.of(raw);
    refresh(api);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (handle(arena.allocator(), e, api.currentUser()) catch false) api.redraw();
}

/// `edit` can't ask for options. Changes apply from the next event on, as a
/// deletion's own event comes here only after `edit`.
fn refresh(api: woy.Api) void {
    bots.ignore.store(api.optionBool("ignoreBots"), .monotonic);
    mine.ignore.store(api.optionBool("ignoreSelf"), .monotonic);
}

fn handle(arena: std.mem.Allocator, e: [*c]const woy.Event, me: u64) !bool {
    if (woy.isEvent(e, "MESSAGE_CREATE")) {
        const M = struct { id: []const u8, author: struct { id: []const u8, bot: bool = false } };
        const m = woy.payload(M, arena, e) orelse return false;
        if (m.author.bot) bots.add(woy.id(m.id));
        if (me != 0 and woy.id(m.author.id) == me) mine.add(woy.id(m.id));
        return false;
    }
    const D = struct { id: ?[]const u8 = null, ids: []const []const u8 = &.{} };
    const d = woy.payload(D, arena, e) orelse return false;
    const before = kept.count();
    if (d.id) |s| try keep(s);
    for (d.ids) |s| try keep(s);
    return kept.count() != before;
}

fn keep(s: []const u8) !void {
    if (keeps(woy.id(s))) try kept.put(gpa, woy.id(s), {});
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
    if (n == 0 or !keeps(woy.id(json[0..n]))) return;
    @memset(json[0..n], '0');
    json[0] = '1';
}

fn measure(_: ?*anyopaque, _: woy.ApiPtr, message: u64, _: [*c]f32, _: [*c]f32) callconv(.c) c_int {
    return @intFromBool(kept.contains(message));
}

fn draw(_: ?*anyopaque, raw: woy.ApiPtr, self: ?*woy.Element, d: ?*woy.Draw) callconv(.c) void {
    const api = woy.Api.of(raw);
    const size = api.elementSize(self);
    const red = api.themeColor(.danger) & 0xffffff00;
    api.rect(d, 0, 0, size[0], size[1], red | 0x26, 0);
    api.rect(d, 0, 0, 3, size[1], red | 0xff, 0);
}

fn start(raw: woy.ApiPtr) callconv(.c) c_int {
    refresh(.of(raw));
    const desc: woy.ElementDesc = .{ .draw = &draw, .measure = &measure, .overlay = 1 };
    return if (woy.Api.of(raw).addElement("message", &desc) != null) 0 else 1;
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
        fn ev(name: [*:0]const u8, json: [:0]const u8) woy.Event {
            return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
        }
    };
    const a = arena.allocator();
    _ = try handle(a, &T.ev("MESSAGE_CREATE", "{\"id\":\"777\",\"author\":{\"id\":\"1\",\"bot\":true}}"), 9);
    var json = "{\"id\":\"777\"}".*;
    hide("MESSAGE_DELETE", &json);
    try std.testing.expectEqualStrings("{\"id\":\"777\"}", &json);
    try std.testing.expect(!try handle(a, &T.ev("MESSAGE_DELETE", "{\"id\":\"777\"}"), 9));
    try std.testing.expect(try handle(a, &T.ev("MESSAGE_DELETE", "{\"id\":\"778\"}"), 9));
    try std.testing.expect(kept.contains(778));

    // Yours only with the option on.
    _ = try handle(a, &T.ev("MESSAGE_CREATE", "{\"id\":\"900\",\"author\":{\"id\":\"9\"}}"), 9);
    try std.testing.expect(keeps(900));
    mine.ignore.store(true, .monotonic);
    defer mine.ignore.store(false, .monotonic);
    try std.testing.expect(!keeps(900));
}
