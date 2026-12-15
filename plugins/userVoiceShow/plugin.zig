// UserVoiceShow: a speaker icon next to people who are in a voice channel.
//
// Ported from Vencord: src/plugins/userVoiceShow
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: Nuckyz, LordElias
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
// Not ported yet: the icon in messages, profiles and the friends list, the
// tooltip with the channel and who is in it, clicking to go there, and the
// locked speaker. Vencord hides people in channels you can't see; we don't
// know permissions, so they get an icon too.

const std = @import("std");
const woy = @import("woycord");
const devs = @import("devs");

pub const plugin: woy.Plugin = .{
    .api_version = woy.api_version,
    .name = "UserVoiceShow",
    .description = "Shows an indicator when a user is in a Voice Channel.",
    .authors = woy.authors(&.{ devs.Nuckyz, devs.LordElias, devs.bep }),
    .tags = woy.tags(&.{ "Voice", "Appearance", "Friends" }),
    .options = woy.options(&.{
        woy.boolOption("showInMemberList", "Show a user's Voice Channel indicator in the member and DMs list", true),
    }),
    .events = woy.events(&.{ "READY_SUPPLEMENTAL", "VOICE_STATE_UPDATE", "PASSIVE_UPDATE_V2", "CHANNEL_CREATE" }),
    .event = &event,
    // Voice states only come in full once, at login.
    .events_when_off = 1,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

const Voice = enum { open, muted, deaf };
/// By (server, user): someone can be in voice in two servers with two clients.
/// Calls in DMs are server 0.
var states: std.AutoHashMapUnmanaged([2]u64, Voice) = .empty;
/// Who a DM is with, by channel: rows in the DM list carry the channel's id.
var dms: std.AutoHashMapUnmanaged(u64, u64) = .empty;

const State = struct {
    user_id: []const u8,
    channel_id: ?[]const u8 = null,
    guild_id: ?[]const u8 = null,
    mute: bool = false,
    deaf: bool = false,
    self_mute: bool = false,
    self_deaf: bool = false,
};
const Channel = struct { id: []const u8, type: u32, recipients: []const struct { id: []const u8 } = &.{} };

fn event(raw: woy.ApiPtr, e: [*c]const woy.Event) callconv(.c) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (handle(arena.allocator(), e) catch false) woy.Api.of(raw).redraw();
}

fn handle(arena: std.mem.Allocator, e: [*c]const woy.Event) !bool {
    if (woy.isEvent(e, "VOICE_STATE_UPDATE")) {
        const s = woy.payload(State, arena, e) orelse return false;
        return set(if (s.guild_id) |g| woy.id(g) else 0, s);
    }
    if (woy.isEvent(e, "CHANNEL_CREATE")) {
        try setDm(woy.payload(Channel, arena, e) orelse return false);
        return false;
    }
    if (woy.isEvent(e, "PASSIVE_UPDATE_V2")) {
        const Passive = struct { guild_id: []const u8, updated_voice_states: []const State = &.{}, removed_voice_states: []const []const u8 = &.{} };
        const p = woy.payload(Passive, arena, e) orelse return false;
        const guild = woy.id(p.guild_id);
        var changed = false;
        for (p.updated_voice_states) |s| changed = try set(guild, s) or changed;
        for (p.removed_voice_states) |user| changed = states.remove(.{ guild, woy.id(user) }) or changed;
        return changed;
    }
    const Ready = struct { guilds: []const struct { id: []const u8, voice_states: []const State = &.{} }, lazy_private_channels: []const Channel = &.{} };
    const r = woy.payload(Ready, arena, e) orelse return false;
    states.clearRetainingCapacity();
    for (r.guilds) |g| for (g.voice_states) |s| {
        _ = try set(woy.id(g.id), s);
    };
    for (r.lazy_private_channels) |c| try setDm(c);
    return true;
}

fn setDm(c: Channel) !void {
    if (c.type == 1 and c.recipients.len == 1) try dms.put(gpa, woy.id(c.id), woy.id(c.recipients[0].id));
}

fn set(guild: u64, s: State) !bool {
    const key = .{ guild, woy.id(s.user_id) };
    if (s.channel_id == null) return states.remove(key);
    const now: Voice = if (s.deaf or s.self_deaf) .deaf else if (s.mute or s.self_mute) .muted else .open;
    const old = try states.fetchPut(gpa, key, now);
    return old == null or old.?.value != now;
}

/// The one in `guild` if there is one, as that's the list being looked at.
fn find(guild: u64, user: u64) ?Voice {
    if (states.get(.{ guild, user })) |v| return v;
    var it = states.iterator();
    while (it.next()) |s| if (s.key_ptr[1] == user) return s.value_ptr.*;
    return null;
}

const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\">";
fn iconOf(v: Voice) [*:0]const u8 {
    return switch (v) {
        .open => svg ++ "<path d=\"M12 3a1 1 0 0 0-1-1h-.06a1 1 0 0 0-.74.32L5.92 7H3a1 1 0 0 0-1 1v8a1 1 0 0 0 1 1h2.92l4.28 4.68a1 1 0 0 0 .74.32H11a1 1 0 0 0 1-1V3ZM15.1 20.75c-.58.14-1.1-.33-1.1-.92v-.03c0-.5.37-.92.85-1.05a7 7 0 0 0 0-13.5A1.11 1.11 0 0 1 14 4.2v-.03c0-.6.52-1.06 1.1-.92a9 9 0 0 1 0 17.5Z\"/><path d=\"M15.16 16.51c-.57.28-1.16-.2-1.16-.83v-.14c0-.43.28-.8.63-1.02a3 3 0 0 0 0-5.04c-.35-.23-.63-.6-.63-1.02v-.14c0-.63.59-1.1 1.16-.83a5 5 0 0 1 0 9.02Z\"/></svg>",
        .muted => svg ++ "<path d=\"m2.7 22.7 20-20a1 1 0 0 0-1.4-1.4l-20 20a1 1 0 1 0 1.4 1.4ZM10.8 17.32c-.21.21-.1.58.2.62V20H9a1 1 0 1 0 0 2h6a1 1 0 1 0 0-2h-2v-2.06A8 8 0 0 0 20 10a1 1 0 0 0-2 0c0 1.45-.52 2.79-1.38 3.83l-.02.02A5.99 5.99 0 0 1 12.32 16a.52.52 0 0 0-.34.15l-1.18 1.18ZM15.36 4.52c.15-.15.19-.38.08-.56A4 4 0 0 0 8 6v4c0 .3.03.58.1.86.07.34.49.43.74.18l6.52-6.52ZM5.06 13.98c.16.28.53.31.75.09l.75-.75c.16-.16.19-.4.08-.61A5.97 5.97 0 0 1 6 10a1 1 0 0 0-2 0c0 1.45.39 2.81 1.06 3.98Z\"/></svg>",
        .deaf => svg ++ "<path d=\"M22.7 2.7a1 1 0 0 0-1.4-1.4l-20 20a1 1 0 1 0 1.4 1.4l20-20ZM17.06 2.94a.48.48 0 0 0-.11-.77A11 11 0 0 0 2.18 16.94c.14.3.53.35.76.12l3.2-3.2c.25-.25.15-.68-.2-.76a5 5 0 0 0-1.02-.1H3.05a9 9 0 0 1 12.66-9.2c.2.09.44.05.59-.1l.76-.76ZM20.2 8.28a.52.52 0 0 1 .1-.58l.76-.76a.48.48 0 0 1 .77.11 11 11 0 0 1-4.5 14.57c-1.27.71-2.73.23-3.55-.74a3.1 3.1 0 0 1-.17-3.78l1.38-1.97a5 5 0 0 1 4.1-2.13h1.86a9.1 9.1 0 0 0-.75-4.72ZM10.1 17.9c.25-.25.65-.18.74.14a3.1 3.1 0 0 1-.62 2.84 2.85 2.85 0 0 1-3.55.74.16.16 0 0 1-.04-.25l3.48-3.48Z\"/></svg>",
    };
}

fn lookup(place: ?*anyopaque, api: woy.Api, key: u64) ?Voice {
    const where: [*:0]const u8 = @ptrCast(place.?);
    return find(api.currentGuild(), if (where[0] == 'd') dms.get(key) orelse return null else key);
}

const size = 16;

fn measure(place: ?*anyopaque, raw: woy.ApiPtr, key: u64, w: [*c]f32, h: [*c]f32) callconv(.c) c_int {
    const api = woy.Api.of(raw);
    if (!api.optionBool("showInMemberList") or lookup(place, api, key) == null) return 0;
    w.* = 4 + size;
    h.* = size;
    return 1;
}

fn draw(place: ?*anyopaque, raw: woy.ApiPtr, self: ?*woy.Element, d: ?*woy.Draw) callconv(.c) void {
    const api = woy.Api.of(raw);
    const v = lookup(place, api, api.elementKey(self)) orelse return;
    api.svg(d, 4, 0, size, size, iconOf(v), api.themeColor(.icon));
}

fn start(raw: woy.ApiPtr) callconv(.c) c_int {
    var failed: c_int = 0;
    for ([_][*:0]const u8{ "member_name", "dm_name" }) |slot| {
        const desc: woy.ElementDesc = .{ .draw = &draw, .measure = &measure, .user = @ptrCast(@constCast(slot)) };
        if (woy.Api.of(raw).addElement(slot, &desc) == null) failed += 1;
    }
    return if (failed == 2) 1 else 0;
}

test "voice states" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const T = struct {
        fn ev(name: [*:0]const u8, json: [:0]const u8) woy.Event {
            return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
        }
    };
    const a = arena.allocator();
    _ = try handle(a, &T.ev("READY_SUPPLEMENTAL",
        \\{"guilds":[{"id":"7","voice_states":[{"user_id":"1","channel_id":"50","self_mute":true}]},{"id":"8"}],"lazy_private_channels":[{"id":"90","type":1,"recipients":[{"id":"1"}]}]}
    ));
    try std.testing.expectEqual(Voice.muted, find(7, 1).?);
    // Seen from another server, or a DM.
    try std.testing.expectEqual(Voice.muted, find(8, dms.get(90).?).?);
    try std.testing.expect(try handle(a, &T.ev("VOICE_STATE_UPDATE",
        \\{"user_id":"1","channel_id":"50","guild_id":"7","self_mute":true,"self_deaf":true}
    )));
    try std.testing.expectEqual(Voice.deaf, find(7, 1).?);
    try std.testing.expect(try handle(a, &T.ev("PASSIVE_UPDATE_V2",
        \\{"guild_id":"7","removed_voice_states":["1"]}
    )));
    try std.testing.expectEqual(null, find(7, 1));
}
