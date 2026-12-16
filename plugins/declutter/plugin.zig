// Declutter: hides parts of Discord's UI that mostly sell something.
//
// Ported from Equicord: src/equicordplugins/declutter
// (https://github.com/Equicord/Equicord, commit 09159f4389993358e59238000783df574d0d1f45).
//
// Copyright (c) 2026 Vendicated and contributors
// Original authors: Leon135, prism, Kyuuhachi, SomeAspy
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

const heli = @import("helicord");
const devs = @import("devs");

const Part = struct { option: [*:0]const u8, text: [*:0]const u8, default: bool, slot: [*:0]const u8 };
const parts = [_]Part{
    .{ .option = "removeGiftButton", .text = "Remove the gift button", .default = true, .slot = "composer_gift" },
    .{ .option = "removeServerBoostInfo", .text = "Remove server boosts above the channel list", .default = true, .slot = "boost_row" },
    .{ .option = "removeMuteMenu", .text = "Remove the arrow next to mute", .default = false, .slot = "mute_menu" },
    .{ .option = "removeDeafenMenu", .text = "Remove the arrow next to deafen", .default = false, .slot = "deafen_menu" },
    .{ .option = "removeNitroAboveDms", .text = "Remove Nitro above the DM list", .default = false, .slot = "dm_nitro" },
    .{ .option = "removeShopAboveDms", .text = "Remove the shop above the DM list", .default = false, .slot = "dm_shop" },
};

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "Declutter",
    .description = "Hides the gift button, boosts, and other parts of Discord's UI.",
    .authors = heli.authors(&.{ devs.Leon135, devs.prism, devs.Kyuuhachi, devs.SomeAspy, devs.bep }),
    .tags = heli.tags(&.{ "Appearance", "Customisation" }),
    .options = heli.options(&options),
    .start = &start,
};

const options = blk: {
    var out: [parts.len]heli.Option = undefined;
    for (parts, &out) |p, *o| o.* = heli.boolOption(p.option, p.text, p.default);
    break :blk out;
};

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const api = heli.Api.of(raw);
    inline for (parts) |p| _ = api.hide(p.slot, &wanted, @constCast(p.option));
    return 0;
}

fn wanted(option: ?*anyopaque, raw: heli.ApiPtr, _: u64) callconv(.c) c_int {
    return @intFromBool(heli.Api.of(raw).optionBool(@ptrCast(option.?)));
}
