// VcNarrator: says who joins and leaves your voice channel.
//
// Ported from Vencord: src/plugins/vcNarrator
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: Ven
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
// Vencord uses the browser's speechSynthesis, which hands the text to the
// system's voices. So does this, without the browser.
//
// Not ported: channel names. Plugins don't get them yet, so {{CHANNEL}} is "your
// channel" or "another channel". Vencord stays quiet in stage channels and
// about your other clients; here both are announced.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "VcNarrator",
    .description = "Announces when users join, leave, or move voice channels via narrator",
    .authors = heli.authors(&.{ devs.Ven, devs.bep }),
    .tags = heli.tags(&.{ "Voice", "Accessibility" }),
    .options = heli.options(&.{
        heli.stringOption("voice", "Voice, by its name in the system. Empty is the system's default", ""),
        heli.intOption("volume", "Narrator Volume, in percent", 100, 0, 100),
        heli.intOption("rate", "Narrator Speed, in percent", 100, 30, 300),
        heli.boolOption("sayOwnName", "Say own name", false),
        heli.boolOption("latinOnly", "Strip non latin characters from names before saying them", false),
        heli.stringOption("joinMessage", "Join Message. Empty for none. Also {{DISPLAY_NAME}}, {{NICKNAME}} and {{CHANNEL}}", "{{USER}} joined"),
        heli.stringOption("leaveMessage", "Leave Message", "{{USER}} left"),
        heli.stringOption("moveMessage", "Move Message", "{{USER}} moved to {{CHANNEL}}"),
        heli.stringOption("muteMessage", "Mute Message (only self for now)", "{{USER}} muted"),
        heli.stringOption("unmuteMessage", "Unmute Message (only self for now)", "{{USER}} unmuted"),
        heli.stringOption("deafenMessage", "Deafen Message (only self for now)", "{{USER}} deafened"),
        heli.stringOption("undeafenMessage", "Undeafen Message (only self for now)", "{{USER}} undeafened"),
    }),
    .events = heli.events(&.{ "READY_SUPPLEMENTAL", "VOICE_STATE_UPDATE", "PASSIVE_UPDATE_V2" }),
    .event = &event,
    // Who is where has to be known before someone moves.
    .events_when_off = 1,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

/// The channel each user is in.
var channels: std.AutoHashMapUnmanaged(u64, u64) = .empty;
var my_mute = false;
var my_deaf = false;

const State = struct {
    user_id: []const u8,
    channel_id: ?[]const u8 = null,
    self_mute: bool = false,
    self_deaf: bool = false,
    member: ?struct {
        nick: ?[]const u8 = null,
        user: ?struct { username: []const u8 = "", global_name: ?[]const u8 = null } = null,
    } = null,
};

const What = enum { join, leave, move, mute, unmute, deafen, undeafen };
const News = struct { what: What, about_me: bool, to_mine: bool };

fn start(_: heli.ApiPtr) callconv(.c) c_int {
    return 0;
}

fn event(raw: heli.ApiPtr, e: [*c]const heli.Event) callconv(.c) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const api = heli.Api.of(raw);
    if (!heli.isEvent(e, "VOICE_STATE_UPDATE")) return remember(a, e) catch {};
    const s = heli.payload(State, a, e) orelse return;
    const news = (update(s, api.currentUser()) catch return) orelse return;
    // Nothing is said while the plugin is off.
    tell(api, a, s, news) catch {};
}

/// What came in without anyone moving just now.
fn remember(a: std.mem.Allocator, e: [*c]const heli.Event) !void {
    if (heli.isEvent(e, "PASSIVE_UPDATE_V2")) {
        const Passive = struct { updated_voice_states: []const State = &.{}, removed_voice_states: []const []const u8 = &.{} };
        const p = heli.payload(Passive, a, e) orelse return;
        for (p.updated_voice_states) |s| try put(heli.id(s.user_id), channelOf(s));
        for (p.removed_voice_states) |user| _ = channels.remove(heli.id(user));
        return;
    }
    const Ready = struct { guilds: []const struct { voice_states: []const State = &.{} } = &.{} };
    const r = heli.payload(Ready, a, e) orelse return;
    channels.clearRetainingCapacity();
    for (r.guilds) |g| for (g.voice_states) |s| try put(heli.id(s.user_id), channelOf(s));
}

fn channelOf(s: State) u64 {
    return if (s.channel_id) |c| heli.id(c) else 0;
}

fn put(user: u64, channel: u64) !void {
    if (channel == 0) _ = channels.remove(user) else try channels.put(gpa, user, channel);
}

/// Take in a voice state, and what there is to say about it.
fn update(s: State, me: u64) !?News {
    const user = heli.id(s.user_id);
    const now = channelOf(s);
    const before = channels.get(user) orelse 0;
    try put(user, now);
    const about_me = user == me and me != 0;
    const was_mute, const was_deaf = .{ my_mute, my_deaf };
    if (about_me) {
        my_mute = s.self_mute;
        my_deaf = s.self_deaf;
    }
    const mine = channels.get(me) orelse 0;
    if (!about_me and (mine == 0 or (now != mine and before != mine))) return null;
    const what: What = if (now != before)
        (if (now == 0) .leave else if (before == 0) .join else .move)
    else if (!about_me or now == 0)
        return null
    else if (my_deaf != was_deaf)
        // Discord mutes you along with it.
        (if (my_deaf) .deafen else .undeafen)
    else if (my_mute != was_mute)
        (if (my_mute) .mute else .unmute)
    else
        return null;
    return .{ .what = what, .about_me = about_me, .to_mine = !about_me and now == mine };
}

fn tell(api: heli.Api, a: std.mem.Allocator, s: State, news: News) !void {
    const template = switch (news.what) {
        inline else => |w| api.optionString(@tagName(w) ++ "Message"),
    };
    const latin = api.optionBool("latinOnly");
    const user = if (s.member) |m| m.user else null;
    const username = if (user) |u| u.username else "";
    const display = if (user) |u| u.global_name orelse username else "";
    const nick = if (s.member) |m| m.nick orelse display else "";
    const silent = news.about_me and !api.optionBool("sayOwnName");
    const text = try fill(a, template, .{
        .USER = if (silent) "" else try clean(a, username, latin),
        .DISPLAY_NAME = if (silent) "" else try clean(a, display, latin),
        .NICKNAME = if (silent) "" else try clean(a, nick, latin),
        .CHANNEL = if (news.what != .move or news.to_mine) "your channel" else "another channel",
    });
    if (text.len == 0) return;
    const percent = struct {
        fn of(i: c_int) f32 {
            return @as(f32, @floatFromInt(i)) / 100;
        }
    }.of;
    _ = api.say(text, try a.dupeSentinel(u8, api.optionString("voice"), 0), percent(api.optionInt("volume")), percent(api.optionInt("rate")));
}

fn fill(a: std.mem.Allocator, template: []const u8, values: anytype) ![:0]const u8 {
    var text = template;
    inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |name|
        text = try std.mem.replaceOwned(u8, a, text, "{{" ++ name ++ "}}", @field(values, name));
    return a.dupeSentinel(u8, std.mem.trim(u8, text, " "), 0);
}

/// A name without what a voice would stumble over or read out: emoji, symbols
/// and runs of underscores.
fn clean(a: std.mem.Allocator, name: []const u8, latin: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = (std.unicode.Utf8View.init(name) catch return "Someone").iterator();
    while (it.nextCodepoint()) |original| {
        const c = plain(original);
        if (!spoken(c, latin)) continue;
        if (c == '_' and std.mem.endsWith(u8, out.items, "_")) continue;
        var buf: [4]u8 = undefined;
        try out.appendSlice(a, buf[0 .. std.unicode.utf8Encode(c, &buf) catch continue]);
    }
    const s = std.mem.trim(u8, out.items, " ");
    return if (s.len == 0) "Someone" else s;
}

/// Letters in fancy styles as what they look like, as NFKC does for these.
fn plain(c: u21) u21 {
    return switch (c) {
        0xff01...0xff5e => c - 0xfee0,
        0x1d400...0x1d6a3 => blk: {
            const i = (c - 0x1d400) % 52;
            break :blk if (i < 26) 'A' + i else 'a' + i - 26;
        },
        0x1d7ce...0x1d7ff => '0' + (c - 0x1d7ce) % 10,
        else => c,
    };
}

fn spoken(c: u21, latin: bool) bool {
    return switch (c) {
        0...0x1f, 0x7f...0xa0 => false,
        '$', '+', '<', '=', '>', '^', '`', '|', '~' => false,
        0x2000...0x206f, 0x20a0...0x20cf, 0x2100...0x2bff => false,
        0xe000...0xf8ff, 0xfe00...0xfe0f, 0xfff0...0xffff => false,
        0x1f000...0x1ffff, 0xe0000...0x10ffff => false,
        else => !latin or c < 0x250 or (c >= 0x1e00 and c < 0x1f00),
    };
}

test "what gets said" {
    channels = .empty;
    defer channels.clearAndFree(gpa);
    my_mute = false;
    my_deaf = false;
    const me = 1;
    const t = struct {
        fn of(user: []const u8, channel: ?[]const u8, mute: bool, deaf: bool) !?What {
            const n = try update(.{ .user_id = user, .channel_id = channel, .self_mute = mute, .self_deaf = deaf }, me) orelse return null;
            return n.what;
        }
    };
    // Nobody is in our channel yet.
    try std.testing.expectEqual(null, try t.of("2", "50", false, false));
    try std.testing.expectEqual(.join, try t.of("1", "50", false, false));
    try std.testing.expectEqual(.join, try t.of("3", "50", false, false));
    try std.testing.expectEqual(null, try t.of("3", "50", true, false));
    try std.testing.expectEqual(.move, try t.of("3", "60", false, false));
    try std.testing.expectEqual(null, try t.of("3", null, false, false));
    try std.testing.expectEqual(.mute, try t.of("1", "50", true, false));
    try std.testing.expectEqual(.deafen, try t.of("1", "50", true, true));
    try std.testing.expectEqual(.undeafen, try t.of("1", "50", false, false));
    try std.testing.expectEqual(.leave, try t.of("2", null, false, false));
    try std.testing.expectEqual(.leave, try t.of("1", null, false, false));
}

test "names" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("bob_x", try clean(a, " bob__x\u{1f600} ", false));
    try std.testing.expectEqualStrings("Bob1", try clean(a, "\u{1d401}\u{1d428}\u{1d41b}\u{ff11}", false));
    try std.testing.expectEqualStrings("Someone", try clean(a, "\u{1f600}", false));
    try std.testing.expectEqualStrings("\u{416}a", try clean(a, "\u{416}a", false));
    try std.testing.expectEqualStrings("a", try clean(a, "\u{416}a", true));
    try std.testing.expectEqualStrings("joined", try fill(a, "{{USER}} joined", .{ .USER = "" }));
}
