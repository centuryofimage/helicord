// NoMiddleClickPaste: the middle mouse button doesn't paste on Linux.
//
// Ported from Vencord: src/plugins/noMiddleClickPaste
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2024 Vendicated and contributors
// Original authors: Darxoon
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
// Only Linux has this kind of paste, so elsewhere the plugin does nothing.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "NoMiddleClickPaste",
    .description = "Disable Linux middle-click paste - Linux only",
    .authors = heli.authors(&.{ devs.Darxoon, devs.bep }),
    .tags = heli.tags(&.{"Utility"}),
    .start = &start,
    .blocks = &blocks,
};

fn start(_: heli.ApiPtr) callconv(.c) c_int {
    return 0;
}

fn blocks(what: [*c]const u8) callconv(.c) c_int {
    return @intFromBool(std.mem.eql(u8, std.mem.span(what), "primary_paste"));
}

test "only the paste" {
    try std.testing.expectEqual(1, blocks("primary_paste"));
    try std.testing.expectEqual(0, blocks("badge"));
}
