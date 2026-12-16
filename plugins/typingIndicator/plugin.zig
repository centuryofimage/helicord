// TypingIndicator: animated dots on a channel in the channel list while someone
// is typing there.
//
// Ported from Vencord: src/plugins/typingIndicator
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: Nuckyz, fawn, Sqaaakoi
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
// Not ported yet: avatars of who is typing, and leaving out muted channels and blocked or ignored users.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "TypingIndicator",
    .description = "Adds an indicator if someone is typing on a channel.",
    .authors = heli.authors(&.{ devs.Nuckyz, devs.fawn, devs.Sqaaakoi, devs.bep }),
    .tags = heli.tags(&.{ "Notifications", "Appearance", "Servers" }),
    .options = heli.options(&.{
        heli.boolOption("includeCurrentChannel", "Show the typing indicator for the currently selected channel", true),
    }),
    .events = heli.events(&.{ "TYPING_START", "MESSAGE_CREATE" }),
    .event = &event,
    .toggled = &toggled,
    .start = &start,
};

/// Discord's clients take someone as typing for 10 seconds after each TYPING_START.
const lasts_ms = 10_000;
const frame_ms = 150;

const Typer = struct {
    channel: u64,
    user: u64,
    left_ms: i32,
    /// As the server shows it; empty if the event didn't say.
    name: [128]u8 = undefined,
    name_len: usize = 0,

    fn shown(t: *const Typer) []const u8 {
        return if (t.name_len > 0) t.name[0..t.name_len] else "Someone";
    }
};
var typers: [256]Typer = undefined;
var typer_count: usize = 0;
var frame: u32 = 0;
var ticking = false;

fn event(raw: heli.ApiPtr, e: [*c]const heli.Event) callconv(.c) void {
    const api = heli.Api.of(raw);
    var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena.deinit();
    if (heli.isEvent(e, "TYPING_START")) {
        const User = struct { username: []const u8 = "", global_name: ?[]const u8 = null };
        const T = struct { channel_id: []const u8, user_id: []const u8, member: ?struct { nick: ?[]const u8 = null, user: User = .{} } = null };
        const t = heli.payload(T, arena.allocator(), e) orelse return;
        // Discord sends back your own typing too.
        if (heli.id(t.user_id) == api.currentUser()) return;
        const name = if (t.member) |m| m.nick orelse m.user.global_name orelse m.user.username else "";
        begin(heli.id(t.channel_id), heli.id(t.user_id), name);
        if (!ticking) ticking = api.setTimer(frame_ms, &tick, null);
    } else {
        const M = struct { channel_id: []const u8, author: struct { id: []const u8 } };
        const m = heli.payload(M, arena.allocator(), e) orelse return;
        if (!finish(heli.id(m.channel_id), heli.id(m.author.id))) return;
    }
    api.redraw();
}

fn begin(channel: u64, user: u64, name: []const u8) void {
    _ = finish(channel, user);
    if (typer_count == typers.len) return;
    const t = &typers[typer_count];
    t.* = .{ .channel = channel, .user = user, .left_ms = lasts_ms };
    // Names are 32 characters at most, so 128 bytes; longer is bogus.
    if (name.len <= t.name.len) {
        @memcpy(t.name[0..name.len], name);
        t.name_len = name.len;
    }
    typer_count += 1;
}

fn finish(channel: u64, user: u64) bool {
    for (typers[0..typer_count], 0..) |t, i| if (t.channel == channel and t.user == user) {
        typer_count -= 1;
        typers[i] = typers[typer_count];
        return true;
    };
    return false;
}

fn expire(ms: i32) void {
    var i: usize = 0;
    while (i < typer_count) {
        typers[i].left_ms -= ms;
        if (typers[i].left_ms > 0) {
            i += 1;
            continue;
        }
        typer_count -= 1;
        typers[i] = typers[typer_count];
    }
}

fn typing(channel: u64) bool {
    for (typers[0..typer_count]) |t| if (t.channel == channel) return true;
    return false;
}

/// Channels whose dots were drawn since the last tick: redrawing the window
/// for an animation nobody can see would be a waste.
var drawn = false;
var had: usize = 0;

fn tick(_: ?*anyopaque, raw: heli.ApiPtr) callconv(.c) void {
    const api = heli.Api.of(raw);
    had = typer_count;
    expire(frame_ms);
    frame +%= 1;
    if (drawn or had != typer_count) api.redraw();
    drawn = false;
    ticking = typer_count > 0 and api.setTimer(frame_ms, &tick, null);
}

/// The timer doesn't run while the plugin is off, so start over.
fn toggled(_: heli.ApiPtr, _: c_int) callconv(.c) void {
    typer_count = 0;
    ticking = false;
}

const dot: f32 = 5;
const spacing: f32 = 3;

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, channel: u64, w: [*c]f32, h: [*c]f32) callconv(.c) c_int {
    const api = heli.Api.of(raw);
    if (!typing(channel)) return 0;
    if (channel == api.currentChannel() and !api.optionBool("includeCurrentChannel")) return 0;
    w.* = 3 * dot + 2 * spacing + 4;
    h.* = 16;
    return 1;
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    drawn = true;
    for (0..3) |i| {
        // Each dot brightens in turn, like Discord's own.
        const phase = (frame + 6 - @as(u32, @intCast(i))) % 6;
        const alpha: u32 = switch (phase) {
            0 => 0xff,
            1, 5 => 0xb0,
            else => 0x60,
        };
        const c = api.themeColor(.text) & 0xffffff00 | alpha;
        const x = 2 + @as(f32, @floatFromInt(i)) * (dot + spacing);
        api.rect(d, x, (16 - dot) / 2, dot, dot, c, dot / 2);
    }
}

fn describe(buf: []u8, channel: u64) ?[]const u8 {
    var who: [3][]const u8 = undefined;
    var n: usize = 0;
    for (typers[0..typer_count]) |*t| if (t.channel == channel) {
        if (n < who.len) who[n] = t.shown();
        n += 1;
    };
    return switch (n) {
        0 => null,
        1 => std.fmt.bufPrint(buf, "{s} is typing...", .{who[0]}) catch null,
        2 => std.fmt.bufPrint(buf, "{s} and {s} are typing...", .{ who[0], who[1] }) catch null,
        3 => std.fmt.bufPrint(buf, "{s}, {s} and {s} are typing...", .{ who[0], who[1], who[2] }) catch null,
        else => "Several people are typing...",
    };
}

fn tooltip(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, tip: [*c]heli.Tooltip) callconv(.c) c_int {
    var buf: [480]u8 = undefined;
    heli.setTooltip(tip, "{s}", .{describe(&buf, heli.Api.of(raw).elementKey(self)) orelse return 0});
    return 1;
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const desc: heli.ElementDesc = .{ .draw = &draw, .measure = &measure, .tooltip = &tooltip };
    const api = heli.Api.of(raw);
    const voice = api.addElement("channel_row", &desc);
    const text = api.addElement("text_channel_row", &desc);
    return if (voice != null or text != null) 0 else 1;
}

test "typing starts, stops and runs out" {
    typer_count = 0;
    begin(5, 1, "Ann");
    begin(5, 1, "Ann");
    begin(5, 2, "Bo");
    begin(6, 3, "");
    try std.testing.expectEqual(3, typer_count);
    var buf: [480]u8 = undefined;
    try std.testing.expectEqualStrings("Ann and Bo are typing...", describe(&buf, 5).?);
    try std.testing.expectEqualStrings("Someone is typing...", describe(&buf, 6).?);
    try std.testing.expectEqual(null, describe(&buf, 7));
    try std.testing.expect(finish(6, 3));
    try std.testing.expect(!typing(6));
    expire(lasts_ms - 1);
    begin(5, 2, "Bo");
    expire(1);
    try std.testing.expectEqual(1, typer_count);
    try std.testing.expect(typing(5));
}
