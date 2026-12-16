// AlwaysTrust: open links without asking first.
//
// Ported from Vencord: src/plugins/alwaysTrust
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: zt, Trwy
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
// Not ported: the option for the dialog about downloads that could be dangerous.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "AlwaysTrust",
    .description = "Removes the annoying untrusted domain popup",
    .authors = heli.authors(&.{ devs.zt, devs.Trwy, devs.bep }),
    .tags = heli.tags(&.{"Utility"}),
    .start = &start,
    .trusts_link = &trustsLink,
};

fn start(_: heli.ApiPtr) callconv(.c) c_int {
    return 0;
}

fn trustsLink(_: [*c]const u8, _: usize) callconv(.c) c_int {
    return 1;
}

test "trusts everything" {
    try std.testing.expectEqual(1, trustsLink("a", 1));
}
