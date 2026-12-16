// NotificationVolume: a volume of its own for Discord's sounds.
//
// Ported from Vencord: src/plugins/notificationVolume
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: philipbry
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

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "NotificationVolume",
    .description = "Save your ears and set a separate volume for notifications and in-app sounds",
    .authors = heli.authors(&.{ devs.philipbry, devs.bep }),
    .tags = heli.tags(&.{ "Notifications", "Voice" }),
    .options = heli.options(&.{
        heli.intOption("notificationVolume", "Notification volume, in percent", 100, 0, 100),
    }),
    .start = &start,
    .options_changed = &optionsChanged,
    .sound = &sound,
};

var percent: std.atomic.Value(u8) = .init(100);

fn start(_: heli.ApiPtr) callconv(.c) c_int {
    return 0;
}

fn optionsChanged(raw: heli.ApiPtr) callconv(.c) void {
    percent.store(@intCast(std.math.clamp(heli.Api.of(raw).optionInt("notificationVolume"), 0, 100)), .monotonic);
}

fn sound(_: [*c]const u8, _: usize, volume: [*c]f32) callconv(.c) c_int {
    const p = percent.load(.monotonic);
    volume.* *= @as(f32, @floatFromInt(p)) / 100;
    return @intFromBool(p != 0);
}

test "scales, and skips the sound at 0" {
    defer percent.store(100, .monotonic);
    var v: f32 = 0.8;
    percent.store(50, .monotonic);
    try std.testing.expectEqual(1, sound("mute", 4, &v));
    try std.testing.expectApproxEqAbs(0.4, v, 0.001);
    percent.store(0, .monotonic);
    try std.testing.expectEqual(0, sound("mute", 4, &v));
}
