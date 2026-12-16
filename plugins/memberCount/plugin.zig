// MemberCount: how many members are online, in total and in voice, above the
// member list.
//
// Ported from Vencord: src/plugins/memberCount
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: V, Commandtechno, Apexo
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
// Not ported yet: the counts in the server tooltip.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "MemberCount",
    .description = "Shows the number of online members, total members, and users in voice channels on the server, above the member list.",
    .authors = heli.authors(&.{ devs.Ven, devs.Commandtechno, devs.Apexo, devs.bep }),
    .tags = heli.tags(&.{ "Servers", "Utility" }),
    .options = heli.options(&.{
        heli.boolOption("voiceActivity", "Show voice activity with the member count", true),
    }),
    .events = heli.events(&.{ "GUILD_MEMBER_LIST_UPDATE", "READY_SUPPLEMENTAL", "VOICE_STATE_UPDATE", "PASSIVE_UPDATE_V2" }),
    .event = &event,
    // Voice states only come in full once, at login.
    .events_when_off = 1,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

const Counts = struct { online: u32, total: u32 };
var counts: std.AutoHashMapUnmanaged(u64, Counts) = .empty;

/// Who is in voice: (server, user). A user can be in one channel per session,
/// and in two servers with two clients.
var voice: std.AutoHashMapUnmanaged([2]u64, void) = .empty;

const VoiceState = struct { user_id: []const u8, channel_id: ?[]const u8 = null, guild_id: ?[]const u8 = null };

fn event(raw: heli.ApiPtr, e: [*c]const heli.Event) callconv(.c) void {
    const api = heli.Api.of(raw);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const changed = handle(arena.allocator(), e) catch return;
    if (changed != 0 and changed == api.currentGuild()) api.redraw();
}

/// Returns the server whose numbers changed, or 0.
fn handle(arena: std.mem.Allocator, e: [*c]const heli.Event) !u64 {
    if (heli.isEvent(e, "GUILD_MEMBER_LIST_UPDATE")) {
        const List = struct { guild_id: []const u8, member_count: u32, groups: []const struct { id: []const u8, count: u32 } };
        const list = heli.payload(List, arena, e) orelse return 0;
        // The list's own groups, so it's who can see this channel, as in Vencord.
        var online: u32 = 0;
        for (list.groups) |g| if (!std.mem.eql(u8, g.id, "offline")) {
            online += g.count;
        };
        const guild = heli.id(list.guild_id);
        try counts.put(gpa, guild, .{ .online = online, .total = list.member_count });
        return guild;
    }
    if (heli.isEvent(e, "VOICE_STATE_UPDATE")) {
        const s = heli.payload(VoiceState, arena, e) orelse return 0;
        const guild = heli.id(s.guild_id orelse return 0);
        try setVoice(guild, s);
        return guild;
    }
    if (heli.isEvent(e, "PASSIVE_UPDATE_V2")) {
        const Passive = struct { guild_id: []const u8, updated_voice_states: []const VoiceState = &.{}, removed_voice_states: []const []const u8 = &.{} };
        const p = heli.payload(Passive, arena, e) orelse return 0;
        const guild = heli.id(p.guild_id);
        for (p.updated_voice_states) |s| try setVoice(guild, s);
        for (p.removed_voice_states) |user| _ = voice.remove(.{ guild, heli.id(user) });
        return guild;
    }
    const Ready = struct { guilds: []const struct { id: []const u8, voice_states: []const VoiceState = &.{} } };
    const r = heli.payload(Ready, arena, e) orelse return 0;
    voice.clearRetainingCapacity();
    for (r.guilds) |g| for (g.voice_states) |s| try setVoice(heli.id(g.id), s);
    return 0;
}

fn setVoice(guild: u64, s: VoiceState) !void {
    const key = .{ guild, heli.id(s.user_id) };
    if (s.channel_id != null) try voice.put(gpa, key, {}) else _ = voice.remove(key);
}

fn inVoice(guild: u64) u32 {
    var n: u32 = 0;
    var it = voice.keyIterator();
    while (it.next()) |k| n += @intFromBool(k[0] == guild);
    return n;
}

const online_icon = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"8\"/></svg>";
const total_icon = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"8\" fill=\"none\" stroke=\"black\" stroke-width=\"4\"/></svg>";
const voice_icon = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 32 32\"><path d=\"M15.6668 3C14.2523 3 12.8958 3.5619 11.8956 4.5621C10.8954 5.56229 10.3335 6.91884 10.3335 8.33333V13.6666C10.3335 15.0811 10.8954 16.4378 11.8956 17.438C12.8958 18.4381 14.2523 19 15.6668 19C17.0813 19 18.4378 18.4381 19.438 17.438C20.4382 16.4378 21.0001 15.0811 21.0001 13.6666V8.33333C21.0001 6.91884 20.4382 5.56229 19.438 4.5621C18.4378 3.5619 17.0813 3 15.6668 3Z\"/><path d=\"M7.66667 13.6666C7.66667 13.313 7.52619 12.9739 7.27614 12.7238C7.02609 12.4738 6.68695 12.3333 6.33333 12.3333C5.97971 12.3333 5.64057 12.4738 5.39052 12.7238C5.14047 12.9739 5 13.313 5 13.6666C4.99911 16.2653 5.94692 18.7749 7.66545 20.7243C9.38399 22.6736 11.7551 23.9285 14.3334 24.2533V27H11.6667C11.3131 27 10.9739 27.1404 10.7239 27.3905C10.4738 27.6405 10.3334 27.9797 10.3334 28.3333C10.3334 28.6869 10.4738 29.0261 10.7239 29.2761C10.9739 29.5262 11.3131 29.6666 11.6667 29.6666H19.6667C20.0203 29.6666 20.3595 29.5262 20.6095 29.2761C20.8596 29.0261 21 28.6869 21 28.3333C21 27.9797 20.8596 27.6405 20.6095 27.3905C20.3595 27.1404 20.0203 27 19.6667 27H17V24.2533C19.5783 23.9285 21.9494 22.6736 23.6679 20.7243C25.3864 18.7749 26.3343 16.2653 26.3334 13.6666C26.3334 13.313 26.1929 12.9739 25.9428 12.7238C25.6928 12.4738 25.3536 12.3333 25 12.3333C24.6464 12.3333 24.3073 12.4738 24.0572 12.7238C23.8072 12.9739 23.6667 13.313 23.6667 13.6666C23.6667 15.7884 22.8238 17.8232 21.3235 19.3235C19.8233 20.8238 17.7884 21.6666 15.6667 21.6666C13.545 21.6666 11.5101 20.8238 10.0098 19.3235C8.50952 17.8232 7.66667 15.7884 7.66667 13.6666Z\"/></svg>";

/// The member list's own width.
const width = 264;
const height = 34;

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, _: u64, w: [*c]f32, h: [*c]f32) callconv(.c) c_int {
    if (!counts.contains(heli.Api.of(raw).currentGuild())) return 0;
    w.* = width;
    h.* = height;
    return 1;
}

const Part = struct { kind: enum { online, total, voice }, n: u32, buf: [24]u8 = undefined, text: [*:0]const u8 = "", x: f32 = 0, w: f32 = 0 };

/// The counts shown and where, for drawing and for the tooltips.
fn arrange(api: heli.Api, parts: *[3]Part) []Part {
    const guild = api.currentGuild();
    const c = counts.get(guild) orelse return &.{};
    const in_voice = if (api.optionBool("voiceActivity")) inVoice(guild) else 0;
    parts.* = .{ .{ .kind = .online, .n = c.online }, .{ .kind = .total, .n = c.total }, .{ .kind = .voice, .n = in_voice } };
    const shown = parts[0..if (in_voice > 0) 3 else 2];
    const gap = 12;
    var total: f32 = -gap;
    for (shown) |*p| {
        p.text = grouped(&p.buf, p.n);
        p.w = 16 + 5 + api.textWidth(p.text, 14, 400);
        total += p.w + gap;
    }
    var x = @max(4, (width - total) / 2);
    for (shown) |*p| {
        p.x = x;
        x += p.w + gap;
    }
    return shown;
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    var parts: [3]Part = undefined;
    for (arrange(api, &parts)) |p| {
        const muted = api.themeColor(.text_muted);
        const icon, const icon_color, const color = switch (p.kind) {
            .online => .{ online_icon, api.themeColor(.online), api.themeColor(.online) },
            .total => .{ total_icon, api.themeColor(.offline), muted },
            .voice => .{ voice_icon, muted, muted },
        };
        api.svg(d, p.x, 11, 16, 16, icon, icon_color);
        api.text(d, p.x + 21, 10, p.text, color);
    }
}

fn tooltip(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, tip: [*c]heli.Tooltip) callconv(.c) c_int {
    var parts: [3]Part = undefined;
    for (arrange(heli.Api.of(raw), &parts)) |p| {
        if (tip[0].x < p.x or tip[0].x >= p.x + p.w) continue;
        tip[0].about_x = p.x;
        tip[0].about_w = p.w;
        switch (p.kind) {
            .online => heli.setTooltip(tip, "{s} online in this channel", .{p.text}),
            .total => heli.setTooltip(tip, "{s} total server members", .{p.text}),
            .voice => heli.setTooltip(tip, "{s} members in voice", .{p.text}),
        }
        return 1;
    }
    return 0;
}

/// 12345 as 12,345.
fn grouped(buf: *[24]u8, n: u32) [*:0]const u8 {
    var digits: [12]u8 = undefined;
    const s = std.fmt.bufPrint(&digits, "{d}", .{n}) catch unreachable;
    var k: usize = 0;
    for (s, 0..) |ch, i| {
        if (i > 0 and (s.len - i) % 3 == 0) {
            buf[k] = ',';
            k += 1;
        }
        buf[k] = ch;
        k += 1;
    }
    buf[k] = 0;
    return @ptrCast(buf);
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const desc: heli.ElementDesc = .{ .draw = &draw, .measure = &measure, .tooltip = &tooltip };
    return if (heli.Api.of(raw).addElement("member_list", &desc) != null) 0 else 1;
}

fn testEvent(name: [*:0]const u8, json: [:0]const u8) heli.Event {
    return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
}

test "counts from events" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try handle(a, &testEvent("READY_SUPPLEMENTAL",
        \\{"guilds":[{"id":"7","voice_states":[{"user_id":"1","channel_id":"50","self_mute":true},{"user_id":"2","channel_id":"51"}]},{"id":"8"}]}
    ));
    try std.testing.expectEqual(2, inVoice(7));
    try std.testing.expectEqual(7, try handle(a, &testEvent("VOICE_STATE_UPDATE",
        \\{"user_id":"1","channel_id":null,"guild_id":"7"}
    )));
    try std.testing.expectEqual(1, inVoice(7));
    _ = try handle(a, &testEvent("PASSIVE_UPDATE_V2",
        \\{"guild_id":"7","updated_voice_states":[{"user_id":"3","channel_id":"50"}],"removed_voice_states":["2"]}
    ));
    try std.testing.expectEqual(1, inVoice(7));
    try std.testing.expectEqual(7, try handle(a, &testEvent("GUILD_MEMBER_LIST_UPDATE",
        \\{"guild_id":"7","id":"everyone","member_count":12345,"online_count":99,"ops":[],"groups":[{"id":"online","count":40},{"id":"123","count":2},{"id":"offline","count":900}]}
    )));
    try std.testing.expectEqual(Counts{ .online = 42, .total = 12345 }, counts.get(7).?);
    var buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings("12,345", std.mem.span(grouped(&buf, 12345)));
    try std.testing.expectEqualStrings("999", std.mem.span(grouped(&buf, 999)));
}
