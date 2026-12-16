// CharacterCounter: how long the message you are writing is.
//
// Ported from Vencord: src/plugins/characterCounter
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2024 Vendicated and contributors
// Original authors: thororen, creations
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
// Not ported yet: the length of the selection. Nitro's limit isn't known here, so
// it's an option. A draft from before Discord started counts once you type.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "CharacterCounter",
    .description = "Adds a character counter to the chat input",
    .authors = heli.authors(&.{ devs.thororen, devs.creations, devs.bep }),
    .tags = heli.tags(&.{"Utility"}),
    .options = heli.options(&.{
        heli.boolOption("colorEffects", "Enable yellow/red colouring as you get closer to the character limit", true),
        heli.boolOption("nitro", "I have Nitro: the limit is 4000 characters", false),
    }),
    .start = &start,
    .composing = &composing,
    .edit_message = &editMessage,
};

/// The channels typed in last, by how many characters are in their box.
const Draft = struct { channel: u64 = 0, count: usize = 0, used: u64 = 0 };
var drafts: [32]Draft = @splat(.{});
var uses: u64 = 0;
/// A message was sent, which empties the box without `composing` hearing of it.
var sent: std.atomic.Value(bool) = .init(false);

fn set(channel: u64, count: usize) void {
    var at = &drafts[0];
    for (&drafts) |*d| {
        if (d.channel == channel) {
            at = d;
            break;
        }
        if (d.used < at.used) at = d;
    }
    uses += 1;
    at.* = .{ .channel = channel, .count = count, .used = uses };
}

fn get(channel: u64) usize {
    for (drafts) |d| if (d.channel == channel and channel != 0) return d.count;
    return 0;
}

/// As Discord counts: UTF-16 units, so most emoji are two.
fn length(text: []const u8) usize {
    return std.unicode.calcUtf16LeLen(text) catch text.len;
}

fn composing(raw: heli.ApiPtr, channel: u64, text: [*c]const u8, len: usize) callconv(.c) void {
    sent.store(false, .monotonic);
    const now = if (len == 0) 0 else length(text[0..len]);
    if (get(channel) == now) return;
    set(channel, now);
    heli.Api.of(raw).redraw();
}

fn editMessage(_: [*c]u8, len: usize, _: usize) callconv(.c) usize {
    sent.store(true, .monotonic);
    return len;
}

const size: f32 = 12;
const weight = 500;
var buf: [32]u8 = undefined;

fn label(api: heli.Api) ?[:0]const u8 {
    if (sent.swap(false, .monotonic)) set(api.currentChannel(), 0);
    const n = get(api.currentChannel());
    if (n == 0) return null;
    return std.fmt.bufPrintSentinel(&buf, "{d}/{d}", .{ n, limit(api) }, 0) catch null;
}

fn limit(api: heli.Api) usize {
    return if (api.optionBool("nitro")) 4000 else 2000;
}

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, _: u64, width: [*c]f32, height: [*c]f32) callconv(.c) c_int {
    const api = heli.Api.of(raw);
    const s = label(api) orelse return 0;
    width.* = @ceil(api.textWidth(s, size, weight)) + 8;
    height.* = 32;
    return 1;
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const s = label(api) orelse return;
    const part = get(api.currentChannel()) * 100 / limit(api);
    const color = if (!api.optionBool("colorEffects") or part < 50)
        api.themeColor(.text_muted)
    else if (part < 75) 0xf0b232ff else if (part < 90) 0xf47b67ff else api.themeColor(.danger);
    api.textStyled(d, 4, (32 - size * 1.3) / 2, s, color, size, weight);
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const desc: heli.ElementDesc = .{ .measure = &measure, .draw = &draw };
    return if (heli.Api.of(raw).addElement("composer_buttons", &desc) == null) 1 else 0;
}

test "drafts" {
    set(5, 10);
    set(6, 20);
    set(5, 11);
    try std.testing.expectEqual(11, get(5));
    try std.testing.expectEqual(20, get(6));
    try std.testing.expectEqual(0, get(7));
    try std.testing.expectEqual(0, get(0));
    // The one not used for longest goes first.
    for (100..131) |c| set(c, 1);
    try std.testing.expectEqual(0, get(6));
    try std.testing.expectEqual(11, get(5));
}

test "length counts like Discord" {
    try std.testing.expectEqual(5, length("h\u{e9}llo"));
    try std.testing.expectEqual(2, length("\u{1f600}"));
}
