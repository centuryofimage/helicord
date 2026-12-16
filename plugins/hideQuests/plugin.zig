// HideQuests: no quests in Discord's UI.
//
// Ported from Equicord: the "disable Quest features" part of
// src/equicordplugins/questify
// (https://github.com/Equicord/Equicord, commit 09159f4389993358e59238000783df574d0d1f45).
//
// Copyright (c) 2026 Vendicated and contributors
// Original author: Etorix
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
    .{ .option = "hideRow", .text = "Hide Quests above the DM list", .default = true, .slot = "dm_quests" },
    .{ .option = "hideBar", .text = "Hide the quest above your user panel", .default = true, .slot = "quest_bar" },
};

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "HideQuests",
    .description = "Hides Discord's quests.",
    .authors = heli.authors(&.{ devs.Etorix, devs.bep }),
    .tags = heli.tags(&.{ "Appearance", "Quests" }),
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
