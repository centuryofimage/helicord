// CallTimer: how long you've been in a voice channel, in the voice panel.
//
// Ported from Vencord: src/plugins/callTimer
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original author: V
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
// Not ported yet: the time others have been connected, in their hover card.
//
// The timer starts at VOICE_SERVER_UPDATE, which Discord sends only to whoever
// joins, right after their voice state.

const std = @import("std");
const woy = @import("woycord");
const devs = @import("devs");

pub const plugin: woy.Plugin = .{
    .api_version = woy.api_version,
    .name = "CallTimer",
    .description = "Adds a timer to vcs.",
    .authors = woy.authors(&.{ devs.Ven, devs.bep }),
    .tags = woy.tags(&.{ "Voice", "Utility" }),
    .options = woy.options(&.{
        woy.selectOption("format", "The timer format", 0, &.{ "30d 23:00:42", "30d 23h 00m 42s" }),
    }),
    .events = woy.events(&.{ "READY_SUPPLEMENTAL", "VOICE_STATE_UPDATE", "VOICE_SERVER_UPDATE" }),
    .event = &event,
    // Turned on during a call, it should know when the call began.
    .events_when_off = 1,
    .toggled = &toggled,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

/// Where everyone is, by (server, user), to tell joining from muting. Calls
/// in DMs are server 0.
var channels: std.AutoHashMapUnmanaged([2]u64, u64) = .empty;
const Join = struct { guild: u64, user: u64, at: u64 };
/// The latest joins, oldest overwritten first.
var joins: [16]Join = @splat(.{ .guild = 0, .user = 0, .at = 0 });
var next_join: usize = 0;
/// How long after a join its VOICE_SERVER_UPDATE may come.
const join_window = 5000;

/// Guessed from the first join if the core doesn't know.
var me: u64 = 0;
var since: ?Join = null;

const State = struct { guild_id: ?[]const u8 = null, user_id: []const u8, channel_id: ?[]const u8 = null };

fn event(raw: woy.ApiPtr, e: [*c]const woy.Event) callconv(.c) void {
    const api = woy.Api.of(raw);
    const own = api.currentUser();
    if (own != 0) me = own;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (handle(arena.allocator(), e, api.nowMs()) catch false) api.redraw();
}

/// True if the timer started, restarted or stopped.
fn handle(arena: std.mem.Allocator, e: [*c]const woy.Event, now: u64) !bool {
    if (woy.isEvent(e, "VOICE_SERVER_UPDATE")) {
        const S = struct { guild_id: ?[]const u8 = null };
        const s = woy.payload(S, arena, e) orelse return false;
        const guild = if (s.guild_id) |g| woy.id(g) else 0;
        // The server of a running call can change too.
        if (since) |j| if (j.guild == guild) return false;
        var latest: ?Join = null;
        for (joins) |j| {
            if (j.user == 0 or (me != 0 and j.user != me) or j.guild != guild or now -| j.at > join_window) continue;
            if (latest == null or j.at >= latest.?.at) latest = j;
        }
        since = latest orelse return false;
        me = since.?.user;
        return true;
    }
    if (woy.isEvent(e, "READY_SUPPLEMENTAL")) {
        const R = struct { guilds: []const struct { id: []const u8, voice_states: []const State = &.{} } };
        const r = woy.payload(R, arena, e) orelse return false;
        channels.clearRetainingCapacity();
        for (r.guilds) |g| for (g.voice_states) |s| {
            if (s.channel_id) |c| try channels.put(gpa, .{ woy.id(g.id), woy.id(s.user_id) }, woy.id(c));
        };
        return false;
    }
    const s = woy.payload(State, arena, e) orelse return false;
    const key = .{ if (s.guild_id) |g| woy.id(g) else 0, woy.id(s.user_id) };
    const mine = me != 0 and key[1] == me;
    const channel = woy.id(s.channel_id orelse {
        _ = channels.remove(key);
        if (!mine or since == null or since.?.guild != key[0]) return false;
        since = null;
        return true;
    });
    const was = try channels.fetchPut(gpa, key, channel);
    if (was) |w| if (w.value == channel) return false;
    const join: Join = .{ .guild = key[0], .user = key[1], .at = now };
    joins[next_join] = join;
    next_join = (next_join + 1) % joins.len;
    // Moving to another channel starts over, as in Vencord.
    if (!mine or since == null) return false;
    since = join;
    return true;
}

fn format(buf: []u8, ms: u64, human: bool) ![:0]const u8 {
    const s = ms / 1000;
    const d, const h, const m, const sec = .{ s / 86400, s / 3600 % 24, s / 60 % 60, s % 60 };
    var w: std.Io.Writer = .fixed(buf);
    if (d > 0) try w.print("{d}d ", .{d});
    if (human) {
        if (d > 0 or h > 0) try w.print("{d}h ", .{h});
        if (d > 0 or h > 0 or m > 0) try w.print("{d}m ", .{m});
        try w.print("{d}s", .{sec});
    } else {
        if (d > 0 or h > 0) try w.print("{d:0>2}:", .{h});
        try w.print("{d:0>2}:{d:0>2}", .{ m, sec });
    }
    try w.writeByte(0);
    const out = w.buffered();
    return out[0 .. out.len - 1 :0];
}

const size = 12;
const weight = 400;

fn measure(_: ?*anyopaque, _: woy.ApiPtr, _: u64, _: [*c]f32, _: [*c]f32) callconv(.c) c_int {
    return @intFromBool(since != null);
}

var ticking = false;

fn draw(_: ?*anyopaque, raw: woy.ApiPtr, _: ?*woy.Element, d: ?*woy.Draw) callconv(.c) void {
    const api = woy.Api.of(raw);
    const join = since orelse return;
    const elapsed = api.nowMs() -| join.at;
    var buf: [48]u8 = undefined;
    const text = format(&buf, elapsed, api.optionInt("format") == 1) catch return;
    api.textStyled(d, 0, 0, text, api.themeColor(.text_muted), size, weight);
    // Only while it's on screen, and just after the next second begins.
    if (!ticking) ticking = api.setTimer(@intCast(1000 - elapsed % 1000 + 10), &tick, null);
}

fn tick(_: ?*anyopaque, raw: woy.ApiPtr) callconv(.c) void {
    ticking = false;
    woy.Api.of(raw).redraw();
}

/// The timer doesn't run while the plugin is off, so start over.
fn toggled(_: woy.ApiPtr, _: c_int) callconv(.c) void {
    ticking = false;
}

fn start(raw: woy.ApiPtr) callconv(.c) c_int {
    const desc: woy.ElementDesc = .{ .width = 120, .height = 16, .draw = &draw, .measure = &measure };
    return if (woy.Api.of(raw).addElement("voice_panel", &desc) != null) 0 else 1;
}

test "formats" {
    var buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings("00:42", try format(&buf, 42_900, false));
    try std.testing.expectEqualStrings("42s", try format(&buf, 42_900, true));
    const long = ((30 * 24 + 23) * 3600 + 42) * 1000;
    try std.testing.expectEqualStrings("30d 23:00:42", try format(&buf, long, false));
    try std.testing.expectEqualStrings("30d 23h 0m 42s", try format(&buf, long, true));
}

test "the timer follows you and nobody else" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const T = struct {
        fn take(a: std.mem.Allocator, name: [*:0]const u8, json: [:0]const u8, now: u64) !bool {
            return handle(a, &woy.Event{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 }, now);
        }
    };
    const a = arena.allocator();
    const state = "VOICE_STATE_UPDATE";
    _ = try T.take(a, "READY_SUPPLEMENTAL", "{\"guilds\":[{\"id\":\"7\",\"voice_states\":[{\"user_id\":\"2\",\"channel_id\":\"50\"}]}]}", 0);
    _ = try T.take(a, state, "{\"guild_id\":\"7\",\"user_id\":\"1\",\"channel_id\":\"50\"}", 10_000);
    // Someone who was there already mutes: not a join.
    _ = try T.take(a, state, "{\"guild_id\":\"7\",\"user_id\":\"2\",\"channel_id\":\"50\"}", 10_010);
    try std.testing.expect(try T.take(a, "VOICE_SERVER_UPDATE", "{\"guild_id\":\"7\"}", 10_100));
    try std.testing.expectEqual(1, me);
    try std.testing.expectEqual(10_000, since.?.at);
    // Others come and go, I mute, the voice server changes.
    try std.testing.expect(!try T.take(a, state, "{\"guild_id\":\"7\",\"user_id\":\"3\",\"channel_id\":\"50\"}", 20_000));
    try std.testing.expect(!try T.take(a, state, "{\"guild_id\":\"7\",\"user_id\":\"1\",\"channel_id\":\"50\"}", 20_001));
    try std.testing.expect(!try T.take(a, "VOICE_SERVER_UPDATE", "{\"guild_id\":\"7\"}", 20_002));
    try std.testing.expectEqual(10_000, since.?.at);
    // Another channel starts over, leaving stops it.
    try std.testing.expect(try T.take(a, state, "{\"guild_id\":\"7\",\"user_id\":\"1\",\"channel_id\":\"51\"}", 30_000));
    try std.testing.expectEqual(30_000, since.?.at);
    try std.testing.expect(try T.take(a, state, "{\"guild_id\":\"7\",\"user_id\":\"1\",\"channel_id\":null}", 40_000));
    try std.testing.expectEqual(null, since);
}
