// PlatformIndicators: icons next to a name for where someone is online: desktop,
// mobile, web, console or VR, in the color of their status there.
//
// Ported from Vencord: src/plugins/platformIndicators
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: kemo, sunnie, Nuckyz, V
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
// Not ported yet: badges in profiles, icons in messages, your own sessions, and
// colorMobileIndicator. The DM list is a Woycord addition.

const std = @import("std");
const woy = @import("woycord");
const devs = @import("devs");

pub const plugin: woy.Plugin = .{
    .api_version = woy.api_version,
    .name = "PlatformIndicators",
    .description = "Adds platform indicators (Desktop, Mobile, Web...) to users.",
    .authors = woy.authors(&.{ devs.kemo, devs.TheSun, devs.Nuckyz, devs.Ven, devs.bep }),
    .tags = woy.tags(&.{"Appearance"}),
    .options = woy.options(&.{
        woy.boolOption("list", "Show indicators in the member list", true),
        woy.boolOption("dms", "Show indicators in the DM list", true),
    }),
    .events = woy.events(&.{ "READY_SUPPLEMENTAL", "PRESENCE_UPDATE", "GUILD_MEMBER_LIST_UPDATE", "CHANNEL_CREATE" }),
    .event = &event,
    // Friends' presences only come in full once, at login.
    .events_when_off = 1,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

const Status = enum(u8) { none, online, idle, dnd };
const Platform = enum { desktop, web, mobile, embedded, vr };
const platforms = std.enums.values(Platform);

/// The status on each platform, by user.
const Where = std.EnumArray(Platform, Status);
var users: std.AutoHashMapUnmanaged(u64, Where) = .empty;

/// Who a DM is with, by channel: rows in the DM list carry the channel's id.
var dms: std.AutoHashMapUnmanaged(u64, u64) = .empty;

const Channel = struct { id: []const u8, type: u32, recipients: []const struct { id: []const u8 } = &.{} };

fn setDm(c: Channel) !void {
    if (c.type == 1 and c.recipients.len == 1) try dms.put(gpa, woy.id(c.id), woy.id(c.recipients[0].id));
}

const ClientStatus = struct {
    desktop: ?[]const u8 = null,
    web: ?[]const u8 = null,
    mobile: ?[]const u8 = null,
    embedded: ?[]const u8 = null,
    vr: ?[]const u8 = null,
};

fn set(user: u64, c: ClientStatus) !bool {
    var w: Where = .initFill(.none);
    var any = false;
    inline for (platforms) |p| if (@field(c, @tagName(p))) |s| {
        const status = std.meta.stringToEnum(Status, s) orelse .none;
        w.set(p, status);
        any = any or status != .none;
    };
    if (!any) return users.remove(user);
    const old = try users.getOrPut(gpa, user);
    const same = old.found_existing and std.mem.eql(Status, &old.value_ptr.values, &w.values);
    old.value_ptr.* = w;
    return !same;
}

fn event(raw: woy.ApiPtr, e: [*c]const woy.Event) callconv(.c) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const changed = handle(arena.allocator(), e) catch return;
    if (changed) woy.Api.of(raw).redraw();
}

const Presence = struct { client_status: ClientStatus = .{}, user: struct { id: []const u8, bot: bool = false } };
const Member = struct { member: ?struct { user: struct { id: []const u8, bot: bool = false }, presence: ?struct { client_status: ClientStatus = .{} } = null } = null };

fn handle(arena: std.mem.Allocator, e: [*c]const woy.Event) !bool {
    var changed = false;
    if (woy.isEvent(e, "PRESENCE_UPDATE")) {
        const p = woy.payload(Presence, arena, e) orelse return false;
        if (p.user.bot) return false;
        return set(woy.id(p.user.id), p.client_status);
    }
    if (woy.isEvent(e, "GUILD_MEMBER_LIST_UPDATE")) {
        const Op = struct { items: []const Member = &.{}, item: ?Member = null };
        const l = woy.payload(struct { ops: []const Op }, arena, e) orelse return false;
        for (l.ops) |op| {
            for (op.items) |m| changed = try setMember(m) or changed;
            if (op.item) |m| changed = try setMember(m) or changed;
        }
        return changed;
    }
    if (woy.isEvent(e, "CHANNEL_CREATE")) {
        try setDm(woy.payload(Channel, arena, e) orelse return false);
        return true;
    }
    const Seen = struct { user_id: []const u8, client_status: ClientStatus = .{} };
    const Ready = struct { merged_presences: struct { friends: []const Seen = &.{}, guilds: []const []const Seen = &.{} }, lazy_private_channels: []const Channel = &.{} };
    const r = woy.payload(Ready, arena, e) orelse return false;
    for (r.lazy_private_channels) |c| try setDm(c);
    for (r.merged_presences.friends) |s| changed = try set(woy.id(s.user_id), s.client_status) or changed;
    for (r.merged_presences.guilds) |g| for (g) |s| {
        changed = try set(woy.id(s.user_id), s.client_status) or changed;
    };
    return changed;
}

fn setMember(m: Member) !bool {
    const x = m.member orelse return false;
    if (x.user.bot) return false;
    return set(woy.id(x.user.id), if (x.presence) |p| p.client_status else .{});
}

const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"";
fn iconOf(p: Platform) [*:0]const u8 {
    return switch (p) {
        .desktop => svg ++ "0 0 24 24\"><path d=\"M4 2.5c-1.103 0-2 .897-2 2v11c0 1.104.897 2 2 2h7v2H7v2h10v-2h-4v-2h7c1.103 0 2-.896 2-2v-11c0-1.103-.897-2-2-2H4Zm16 2v9H4v-9h16Z\"/></svg>",
        .web => svg ++ "0 0 24 24\"><path d=\"M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2Zm-1 17.93c-3.95-.49-7-3.85-7-7.93 0-.62.08-1.21.21-1.79L9 15v1c0 1.1.9 2 2 2v1.93Zm6.9-2.54c-.26-.81-1-1.39-1.9-1.39h-1v-3c0-.55-.45-1-1-1H8v-2h2c.55 0 1-.45 1-1V7h2c1.1 0 2-.9 2-2v-.41c2.93 1.19 5 4.06 5 7.41 0 2.08-.8 3.97-2.1 5.39Z\"/></svg>",
        .mobile => svg ++ "0 0 1000 1500\"><path d=\"M 187 0 L 813 0 C 916.277 0 1000 83.723 1000 187 L 1000 1313 C 1000 1416.277 916.277 1500 813 1500 L 187 1500 C 83.723 1500 0 1416.277 0 1313 L 0 187 C 0 83.723 83.723 0 187 0 Z M 125 1000 L 875 1000 L 875 250 L 125 250 Z M 500 1125 C 430.964 1125 375 1180.964 375 1250 C 375 1319.036 430.964 1375 500 1375 C 569.036 1375 625 1319.036 625 1250 C 625 1180.964 569.036 1125 500 1125 Z\"/></svg>",
        .embedded => svg ++ "0 0 24 24\"><path d=\"M3.06 20.4q-1.53 0-2.37-1.065T.06 16.74l1.26-9q.27-1.8 1.605-2.97T6.06 3.6h11.88q1.8 0 3.135 1.17t1.605 2.97l1.26 9q.21 1.53-.63 2.595T20.94 20.4q-.63 0-1.17-.225T18.78 19.5l-2.7-2.7H7.92l-2.7 2.7q-.45.45-.99.675t-1.17.225Zm14.94-7.2q.51 0 .855-.345T19.2 12q0-.51-.345-.855T18 10.8q-.51 0-.855.345T16.8 12q0 .51.345 .855T18 13.2Zm-2.4-3.6q.51 0 .855-.345T16.8 8.4q0-.51-.345-.855T15.6 7.2q-.51 0-.855.345T14.4 8.4q0 .51.345 .855T15.6 9.6ZM6.9 13.2h1.8v-2.1h2.1v-1.8h-2.1v-2.1h-1.8v2.1h-2.1v1.8h2.1v2.1Z\"/></svg>",
        .vr => svg ++ "0 4 24 16\"><path d=\"M8.46 8.64a1 1 0 0 1 1 1c0 .44-.3.8-.72.92l-.11.07c-.08.06-.2.19-.2.41a.99.99 0 0 1-.98.86h-.06a1 1 0 0 1-.94-1.05l.02-.32c.05-1.06.92-1.9 1.99-1.9ZM15.55 5a5.5 5.5 0 0 1 5.15 3.67h.3a2 2 0 0 1 2 2v3.18a2 2 0 0 1-2 1.99h-.2A4.54 4.54 0 0 1 16.55 19a4.45 4.45 0 0 1-3.6-1.83 1.2 1.2 0 0 0-1.9 0 4.44 4.44 0 0 1-3.9 1.82 4.54 4.54 0 0 1-3.94-3.15H3a2 2 0 0 1-2-2v-3.18c0-1.1.9-1.99 2-1.99h.3A5.5 5.5 0 0 1 8.46 5h7.09Zm-7.1 2C6.6 7 5.06 8.5 4.97 10.41l-.02.66v3.18c0 1.43 1.05 2.66 2.34 2.74.85.06 1.63-.32 2.14-1.01a3.2 3.2 0 0 1 2.57-1.3c1 0 1.97.48 2.57 1.3.5.69 1.3 1.08 2.14 1.01 1.3-.08 2.34-1.31 2.34-2.74l-.02-3.84a3.54 3.54 0 0 0-3.49-3.43H8.45Z\"/></svg>",
    };
}

/// The status of the user an element is for, given its place's option.
fn lookup(option: [*:0]const u8, key: u64) ?Where {
    return users.get(if (option[0] == 'd') dms.get(key) orelse return null else key);
}

const size = 14;
const gap = 2;

fn measure(user: ?*anyopaque, raw: woy.ApiPtr, key: u64, w: [*c]f32, h: [*c]f32) callconv(.c) c_int {
    const option: [*:0]const u8 = @ptrCast(user.?);
    if (!woy.Api.of(raw).optionBool(option)) return 0;
    const where = lookup(option, key) orelse return 0;
    var n: f32 = 0;
    for (where.values) |s| n += @floatFromInt(@intFromBool(s != .none));
    if (n == 0) return 0;
    w.* = 4 + n * (size + gap);
    h.* = size;
    return 1;
}

fn draw(user: ?*anyopaque, raw: woy.ApiPtr, self: ?*woy.Element, d: ?*woy.Draw) callconv(.c) void {
    const api = woy.Api.of(raw);
    const where = lookup(@ptrCast(user.?), api.elementKey(self)) orelse return;
    var x: f32 = 4;
    for (platforms) |p| {
        const color = switch (where.get(p)) {
            .none => continue,
            .online => api.themeColor(.online),
            .idle => api.themeColor(.idle),
            .dnd => api.themeColor(.dnd),
        };
        api.svg(d, x, 0, size, size, iconOf(p), color);
        x += size + gap;
    }
}

fn tooltip(user: ?*anyopaque, raw: woy.ApiPtr, self: ?*woy.Element, tip: [*c]woy.Tooltip) callconv(.c) c_int {
    const where = lookup(@ptrCast(user.?), woy.Api.of(raw).elementKey(self)) orelse return 0;
    var x: f32 = 4;
    for (platforms) |p| {
        if (where.get(p) == .none) continue;
        if (tip[0].x < x + size + gap) {
            tip[0].about_x = x;
            tip[0].about_w = size;
            woy.setTooltip(tip, "{s}", .{switch (p) {
                .desktop => "Desktop",
                .web => "Web",
                .mobile => "Mobile",
                .embedded => "Embedded (Console or Game)",
                .vr => "VR",
            }});
            return 1;
        }
        x += size + gap;
    }
    return 0;
}

fn start(raw: woy.ApiPtr) callconv(.c) c_int {
    const api = woy.Api.of(raw);
    var failed: c_int = 0;
    // The option that turns each place off is its `user`.
    for ([_][2][*:0]const u8{ .{ "member_name", "list" }, .{ "dm_name", "dms" } }) |place| {
        const desc: woy.ElementDesc = .{ .draw = &draw, .measure = &measure, .tooltip = &tooltip, .user = @ptrCast(@constCast(place[1])) };
        if (api.addElement(place[0], &desc) == null) failed += 1;
    }
    return if (failed == 2) 1 else 0;
}

test "platforms from presences" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const T = struct {
        fn ev(name: [*:0]const u8, json: [:0]const u8) woy.Event {
            return .{ .name = name, .json = json.ptr, .json_len = json.len, .sequence = 1 };
        }
    };
    const a = arena.allocator();
    try std.testing.expect(try handle(a, &T.ev("READY_SUPPLEMENTAL",
        \\{"merged_presences":{"friends":[{"user_id":"1","client_status":{"desktop":"dnd","mobile":"idle"}}],"guilds":[[{"user_id":"2","client_status":{"web":"online"}}]]},"lazy_private_channels":[{"id":"90","type":1,"recipients":[{"id":"1"}]},{"id":"91","type":3,"recipients":[{"id":"2"}]}]}
    )));
    try std.testing.expectEqual(Status.idle, users.get(1).?.get(.mobile));
    try std.testing.expectEqual(Status.online, users.get(2).?.get(.web));
    try std.testing.expectEqual(Status.dnd, lookup("dms", 90).?.get(.desktop));
    try std.testing.expectEqual(null, lookup("dms", 91));
    // The same again changes nothing, so nothing is redrawn.
    const again = T.ev("PRESENCE_UPDATE",
        \\{"user":{"id":"2"},"status":"online","client_status":{"web":"online"},"activities":[]}
    );
    try std.testing.expect(!try handle(a, &again));
    try std.testing.expect(try handle(a, &T.ev("PRESENCE_UPDATE",
        \\{"user":{"id":"1"},"status":"offline","client_status":{}}
    )));
    try std.testing.expectEqual(null, users.get(1));
    try std.testing.expect(try handle(a, &T.ev("GUILD_MEMBER_LIST_UPDATE",
        \\{"ops":[{"op":"SYNC","items":[{"group":{"id":"online"}},{"member":{"user":{"id":"3"},"presence":{"client_status":{"vr":"online"}}}}]}]}
    )));
    try std.testing.expectEqual(Status.online, users.get(3).?.get(.vr));
}
