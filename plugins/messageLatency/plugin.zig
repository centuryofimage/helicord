// MessageLatency: marks messages that took long to send.
//
// Ported from Vencord: src/plugins/messageLatency
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2024 Vendicated and contributors
// Original author: arHSM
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
// A message's id has the time the server got it, and its nonce, made by the
// sender's client, the time it was sent. Only messages that arrive while
// Discord runs have a nonce.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "MessageLatency",
    .description = "Displays an indicator for messages that took ≥n seconds to send.",
    .authors = heli.authors(&.{ devs.arHSM, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Utility" }),
    .options = heli.options(&.{
        heli.intOption("latency", "Threshold in seconds for latency indicator", 2, 0, 60),
        heli.boolOption("detectDiscordKotlin", "Detect old Discord Android clients", true),
        heli.boolOption("showMillis", "Show milliseconds", false),
        heli.boolOption("ignoreSelf", "Don't add indicator to your own messages", false),
    }),
    .events = heli.events(&.{"MESSAGE_CREATE"}),
    .event = &event,
    .start = &start,
};

const gpa = std.heap.smp_allocator;

const Sent = struct { ms: i64, author: u64, silent: bool = false };

/// Server time minus the sender's time in ms, by message. All of them, not
/// just the late ones, because the threshold can change. UI thread only.
var deltas: std.AutoHashMapUnmanaged(u64, Sent) = .empty;
/// The order they came in, to forget the oldest.
var order: [4096]u64 = @splat(0);
var next: usize = 0;

fn event(raw: heli.ApiPtr, e: [*c]const heli.Event) callconv(.c) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (handle(arena.allocator(), e) catch false) heli.Api.of(raw).redraw();
}

fn handle(arena: std.mem.Allocator, e: [*c]const heli.Event) !bool {
    const M = struct { id: []const u8, nonce: std.json.Value = .null, flags: u64 = 0, author: struct { id: []const u8, bot: bool = false } };
    const m = heli.payload(M, arena, e) orelse return false;
    // Bots' nonces are rarely snowflakes.
    if (m.author.bot) return false;
    const nonce: u64 = switch (m.nonce) {
        .string => |s| std.fmt.parseInt(u64, s, 10) catch return false,
        .integer => |n| std.math.cast(u64, n) orelse return false,
        else => return false,
    };
    const id = heli.id(m.id);
    // Other clients may send anything that's unique.
    if (id == 0 or nonce < 1 << 50) return false;
    if (order[next] != 0) _ = deltas.remove(order[next]);
    order[next] = id;
    next = (next + 1) % order.len;
    try deltas.put(gpa, id, .{ .ms = timestamp(id) - timestamp(nonce), .author = heli.id(m.author.id), .silent = m.flags & suppress_notifications != 0 });
    return true;
}

/// The message flag of @silent.
const suppress_notifications = 1 << 12;

/// Milliseconds since Discord's epoch.
fn timestamp(snowflake: u64) i64 {
    return @intCast(snowflake >> 22);
}

/// Old Discord Android clients are off by about 17 days.
const kotlin_delay = 1471228928;
const day = 86400000;
/// Past this it's a joke or a broken clock, not latency.
const troll_limit = 2 * 60 * 1000;

const Options = struct {
    latency: i64,
    kotlin: bool,
    millis: bool,

    fn of(api: heli.Api) Options {
        return .{ .latency = @as(i64, api.optionInt("latency")) * 1000, .kotlin = api.optionBool("detectDiscordKotlin"), .millis = api.optionBool("showMillis") };
    }
};

const Look = enum { kotlin, muted, danger, warning };
const Verdict = struct { ms: u64, late: bool, ahead: bool, kotlin: bool, look: Look };

fn judge(raw_delta: i64, o: Options) ?Verdict {
    var delta = raw_delta;
    if (!o.millis) delta = @divFloor(delta + 500, 1000) * 1000;
    var kotlin = false;
    if (-delta >= kotlin_delay - day) {
        kotlin = o.kotlin;
        delta += kotlin_delay;
    }
    const ahead = delta < 0;
    const late = @abs(delta) >= o.latency;
    if (!late and !kotlin) return null;
    return .{
        .ms = @abs(delta),
        .late = late,
        .ahead = ahead,
        .kotlin = kotlin,
        .look = if (kotlin) .kotlin else if (delta >= troll_limit or ahead) .muted else if (delta >= o.latency * 2) .danger else .warning,
    };
}

/// "1 minute and 5 seconds", as Vencord words it.
fn duration(w: *std.Io.Writer, ms: u64, millis: bool) !void {
    const parts = [_]struct { u64, []const u8 }{
        .{ ms / day, "day" },
        .{ ms / 3600000 % 24, "hour" },
        .{ ms / 60000 % 60, "minute" },
        .{ ms / 1000 % 60, "second" },
        .{ ms % 1000, "millisecond" },
    };
    const last: usize = if (millis) 4 else 3;
    var any = false;
    for (parts[0 .. last + 1], 0..) |p, i| {
        if (p[0] == 0) continue;
        if (any) try w.writeAll(if (i == last) " and " else " ");
        any = true;
        try w.print("{d} {s}{s}", .{ p[0], p[1], if (p[0] > 1) "s" else "" });
    }
    if (!any) try w.writeAll("0 seconds");
}

fn explain(w: *std.Io.Writer, v: Verdict, millis: bool) !void {
    const suspected = "User is suspected to be on an old Discord Android client";
    if (!v.late) return w.writeAll(suspected);
    try w.writeAll(if (v.ahead) "This user's clock is " else "This message was sent with a delay of ");
    try duration(w, v.ms, millis);
    try w.writeAll(if (v.ahead) " ahead." else ".");
    if (v.kotlin) try w.writeAll(" " ++ suspected ++ ".");
}

const icon_size = 12;

/// How far after the time. On @silent messages Discord has a bell there.
fn iconX(message: u64) f32 {
    const d = deltas.get(message) orelse return 6;
    return if (d.silent) 24 else 6;
}

fn bars(comptime paths: []const u8) [*:0]const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\" viewBox=\"0 0 16 16\">" ++ paths ++ "</svg>";
}
const bar_1 = "<path d=\"M4.8 12C4.8 11.56 4.51 11.2 4.16 11.2H2.24C1.89 11.2 1.6 11.56 1.6 12V13.6C1.6 14.04 1.89 14.4 2.24 14.4H4.16C4.51 14.4 4.8 14.04 4.8 13.6Z\"/>";
const bar_2 = "<path d=\"M9.6 7.13C9.6 6.73 9.31 6.4 8.96 6.4H7.04C6.69 6.4 6.4 6.73 6.4 7.13V13.67C6.4 14.07 6.69 14.4 7.04 14.4H8.96C9.31 14.4 9.6 14.07 9.6 13.67Z\"/>";
const bar_3 = "<path d=\"M14.4 2.31C14.4 1.92 14.11 1.6 13.76 1.6H11.84C11.49 1.6 11.2 1.92 11.2 2.31V13.69C11.2 14.08 11.49 14.4 11.84 14.4H13.76C14.11 14.4 14.4 14.08 14.4 13.69Z\"/>";

fn verdict(api: heli.Api, message: u64) ?Verdict {
    const d = deltas.get(message) orelse return null;
    if (api.optionBool("ignoreSelf") and d.author == api.currentUser()) return null;
    return judge(d.ms, .of(api));
}

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, message: u64, w: [*c]f32, h: [*c]f32) callconv(.c) c_int {
    if (verdict(.of(raw), message) == null) return 0;
    w.* = iconX(message) + icon_size;
    h.* = icon_size;
    return 1;
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const v = verdict(api, api.elementKey(self)) orelse return;
    const x = iconX(api.elementKey(self));
    const y = (api.elementSize(self)[1] - icon_size) / 2;
    const muted = api.themeColor(.offline);
    api.svg(d, x, y, icon_size, icon_size, comptime bars(bar_1 ++ bar_2 ++ bar_3), muted);
    switch (v.look) {
        .muted => {},
        .danger => api.svg(d, x, y, icon_size, icon_size, comptime bars(bar_1), api.themeColor(.danger)),
        .warning => api.svg(d, x, y, icon_size, icon_size, comptime bars(bar_1 ++ bar_2), api.themeColor(.idle)),
        .kotlin => api.svg(d, x, y, icon_size, icon_size, comptime bars(bar_1 ++ bar_2), api.themeColor(.online)),
    }
}

fn tooltip(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, tip: [*c]heli.Tooltip) callconv(.c) c_int {
    const t = &tip[0];
    const api = heli.Api.of(raw);
    const v = verdict(api, api.elementKey(self)) orelse return 0;
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    explain(&w, v, api.optionBool("showMillis")) catch return 0;
    heli.setTooltip(tip, "{s}", .{w.buffered()});
    t.about_x = iconX(api.elementKey(self));
    t.about_w = icon_size;
    return 1;
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const desc: heli.ElementDesc = .{ .draw = &draw, .measure = &measure, .tooltip = &tooltip };
    return if (heli.Api.of(raw).addElement("message_name", &desc) != null) 0 else 1;
}

test "latency" {
    const o: Options = .{ .latency = 2000, .kotlin = true, .millis = false };
    try std.testing.expectEqual(null, judge(1400, o));
    try std.testing.expectEqual(Look.warning, judge(2600, o).?.look);
    try std.testing.expectEqual(Look.danger, judge(4000, o).?.look);
    try std.testing.expectEqual(Look.muted, judge(troll_limit, o).?.look);
    try std.testing.expect(judge(-5000, o).?.ahead);
    const old = judge(-kotlin_delay + 300, o).?;
    try std.testing.expect(old.kotlin and !old.late);

    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try explain(&w, judge(65_100, o).?, false);
    try std.testing.expectEqualStrings("This message was sent with a delay of 1 minute and 5 seconds.", w.buffered());
    w = .fixed(&buf);
    try explain(&w, judge(-3000, o).?, false);
    try std.testing.expectEqualStrings("This user's clock is 3 seconds ahead.", w.buffered());
}

test "only snowflake nonces from people count" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const T = struct {
        fn take(a: std.mem.Allocator, json: [:0]const u8) !bool {
            return handle(a, &heli.Event{ .name = "MESSAGE_CREATE", .json = json.ptr, .json_len = json.len, .sequence = 1 });
        }
    };
    const a = arena.allocator();
    // 3000 ms apart.
    try std.testing.expect(try T.take(a, "{\"id\":\"1300000012582912000\",\"nonce\":\"1300000000000000000\",\"author\":{\"id\":\"1\"}}"));
    try std.testing.expectEqual(3000, deltas.get(1300000012582912000).?.ms);
    try std.testing.expectEqual(6, iconX(1300000012582912000));
    _ = try T.take(a, "{\"id\":\"1300000012582912004\",\"nonce\":\"1300000000000000000\",\"flags\":4096,\"author\":{\"id\":\"1\"}}");
    try std.testing.expectEqual(24, iconX(1300000012582912004));
    try std.testing.expect(!try T.take(a, "{\"id\":\"1300000012582912001\",\"nonce\":\"1300000000000000000\",\"author\":{\"id\":\"1\",\"bot\":true}}"));
    try std.testing.expect(!try T.take(a, "{\"id\":\"1300000012582912002\",\"nonce\":\"abc\",\"author\":{\"id\":\"1\"}}"));
    try std.testing.expect(!try T.take(a, "{\"id\":\"1300000012582912003\",\"author\":{\"id\":\"1\"}}"));
}
