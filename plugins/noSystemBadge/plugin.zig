// NoSystemBadge: no unread badge on the taskbar and tray icons.
//
// Ported from Vencord: src/plugins/noSystemBadge.discordDesktop
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: rushii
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
// Takes effect the next time the number of unread messages changes.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "NoSystemBadge",
    .description = "Disables the taskbar and system tray unread count badge.",
    .authors = heli.authors(&.{ devs.rushii, devs.bep }),
    .tags = heli.tags(&.{ "Notifications", "Appearance" }),
    .start = &start,
    .blocks = &blocks,
};

fn start(_: heli.ApiPtr) callconv(.c) c_int {
    return 0;
}

fn blocks(what: [*c]const u8) callconv(.c) c_int {
    return @intFromBool(std.mem.eql(u8, std.mem.span(what), "badge"));
}

test "only the badge" {
    try std.testing.expectEqual(1, blocks("badge"));
    try std.testing.expectEqual(0, blocks("primary_paste"));
}
