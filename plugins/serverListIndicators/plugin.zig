// ServerListIndicators: how many friends are online, or how many servers you're
// in, above the server list.
//
// Ported from Vencord: src/plugins/serverListIndicators
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: rini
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
// Not ported yet: counting servers you've asked to join.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

const Mode = enum(c_int) { friends, servers, both };

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "ServerListIndicators",
    .description = "Add online friend count or server count in the server list.",
    .authors = heli.authors(&.{ devs.Rini, devs.bep }),
    .tags = heli.tags(&.{ "Servers", "Appearance" }),
    .options = heli.options(&.{
        heli.selectOption("mode", "Mode", @backingInt(Mode.friends), &.{ "Only online friend count", "Only server count", "Both server and online friend counts" }),
    }),
    .events = heli.events(&.{ "READY_SUPPLEMENTAL", "PRESENCE_UPDATE", "RELATIONSHIP_REMOVE", "GUILD_CREATE", "GUILD_DELETE" }),
    .event = &event,
    // Friends and servers only come in full once, at login.
    .events_when_off = 1,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

/// Friends seen online since login, and whether they are now. The friend list
/// itself is in READY, which isn't JSON.
var friends: std.AutoHashMapUnmanaged(u64, bool) = .empty;
var servers: std.AutoHashMapUnmanaged(u64, void) = .empty;
var online: u32 = 0;

fn event(raw: heli.ApiPtr, e: [*c]const heli.Event) callconv(.c) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const before = .{ online, servers.count() };
    handle(arena.allocator(), e) catch return;
    if (before[0] != online or before[1] != servers.count()) heli.Api.of(raw).redraw();
}

fn handle(arena: std.mem.Allocator, e: [*c]const heli.Event) !void {
    const Id = struct { id: []const u8, unavailable: bool = false };
    if (heli.isEvent(e, "PRESENCE_UPDATE")) {
        const P = struct { user: struct { id: []const u8 }, status: []const u8, guild_id: ?[]const u8 = null };
        const p = heli.payload(P, arena, e) orelse return;
        const user = heli.id(p.user.id);
        // A presence without a server is a friend's.
        if (p.guild_id == null or friends.contains(user)) try setOnline(user, !std.mem.eql(u8, p.status, "offline"));
    } else if (heli.isEvent(e, "RELATIONSHIP_REMOVE")) {
        const r = heli.payload(Id, arena, e) orelse return;
        try setOnline(heli.id(r.id), false);
        _ = friends.remove(heli.id(r.id));
    } else if (heli.isEvent(e, "GUILD_CREATE")) {
        const g = heli.payload(Id, arena, e) orelse return;
        try servers.put(gpa, heli.id(g.id), {});
    } else if (heli.isEvent(e, "GUILD_DELETE")) {
        const g = heli.payload(Id, arena, e) orelse return;
        // Unavailable is an outage; we're still in it.
        if (!g.unavailable) _ = servers.remove(heli.id(g.id));
    } else {
        const Ready = struct {
            guilds: []const Id,
            merged_presences: struct { friends: []const struct { user_id: []const u8, status: []const u8 = "online" } = &.{} },
        };
        const r = heli.payload(Ready, arena, e) orelse return;
        servers.clearRetainingCapacity();
        friends.clearRetainingCapacity();
        online = 0;
        for (r.guilds) |g| try servers.put(gpa, heli.id(g.id), {});
        for (r.merged_presences.friends) |f| try setOnline(heli.id(f.user_id), !std.mem.eql(u8, f.status, "offline"));
    }
}

fn setOnline(user: u64, now: bool) !void {
    const f = try friends.getOrPut(gpa, user);
    const was = f.found_existing and f.value_ptr.*;
    f.value_ptr.* = now;
    if (now and !was) online += 1;
    if (was and !now) online -= 1;
}

/// The server rail's width.
const width = 72;
const line = 16;

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, _: u64, w: [*c]f32, h: [*c]f32) callconv(.c) c_int {
    // Takes its space before the counts are in: the list keeps the height it
    // measured first. For the same reason a new mode, or turning the plugin on,
    // only looks right once the list measures again (a resize or a restart).
    const mode: Mode = @fromBackingInt(@intCast(heli.Api.of(raw).optionInt("mode")));
    w.* = width;
    h.* = if (mode == .both) 2 * line else line;
    return 1;
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    if (servers.count() == 0) return;
    const api = heli.Api.of(raw);
    const mode: Mode = @fromBackingInt(@intCast(api.optionInt("mode")));
    var y: f32 = 0;
    if (mode != .servers) {
        label(api, d, y, "{d} ONLINE", online);
        y += line;
    }
    if (mode != .friends) label(api, d, y, "{d} SERVERS", servers.count());
}

fn label(api: heli.Api, d: ?*heli.Draw, y: f32, comptime fmt: []const u8, n: u32) void {
    var buf: [32]u8 = undefined;
    const s = std.fmt.bufPrintSentinel(&buf, fmt, .{n}, 0) catch return;
    api.textStyled(d, (width - api.textWidth(s, 12, 600)) / 2, y, s, api.themeColor(.text), 12, 600);
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const desc: heli.ElementDesc = .{ .draw = &draw, .measure = &measure };
    return if (heli.Api.of(raw).addElement("server_list", &desc) != null) 0 else 1;
}

test "counts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const T = struct {
        fn ev(name: [*:0]const u8, json: [:0]const u8) heli.Event {
            return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
        }
    };
    const a = arena.allocator();
    try handle(a, &T.ev("READY_SUPPLEMENTAL",
        \\{"guilds":[{"id":"7"},{"id":"8"}],"merged_presences":{"friends":[{"user_id":"1","status":"idle"},{"user_id":"2","status":"dnd"}],"guilds":[]}}
    ));
    try std.testing.expectEqual(2, online);
    // A stranger from a server, a friend coming online, a friend leaving.
    try handle(a, &T.ev("PRESENCE_UPDATE", "{\"user\":{\"id\":\"9\"},\"status\":\"online\",\"guild_id\":\"7\"}"));
    try std.testing.expectEqual(2, online);
    try handle(a, &T.ev("PRESENCE_UPDATE", "{\"user\":{\"id\":\"3\"},\"status\":\"online\"}"));
    try std.testing.expectEqual(3, online);
    try handle(a, &T.ev("PRESENCE_UPDATE", "{\"user\":{\"id\":\"1\"},\"status\":\"offline\",\"guild_id\":\"7\"}"));
    try std.testing.expectEqual(2, online);
    try handle(a, &T.ev("GUILD_DELETE", "{\"id\":\"8\",\"unavailable\":true}"));
    try std.testing.expectEqual(2, servers.count());
    try handle(a, &T.ev("GUILD_DELETE", "{\"id\":\"8\"}"));
    try std.testing.expectEqual(1, servers.count());
}
