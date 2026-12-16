// FixSpotifyEmbeds: Spotify embeds at a volume you choose.
//
// Ported from Vencord: src/plugins/fixSpotifyEmbeds.desktop
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: V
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
// Unlike in Vencord, a new volume is for embeds opened after that: the pages that
// are open run in another process.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "FixSpotifyEmbeds",
    .description = "Fixes spotify embeds being incredibly loud by letting you customise the volume",
    .authors = heli.authors(&.{ devs.Ven, devs.bep }),
    .tags = heli.tags(&.{ "Media", "Customisation" }),
    .options = heli.options(&.{
        heli.intOption("volume", "The volume % to set for spotify embeds. Anything above 10% is veeeery loud", 10, 0, 100),
    }),
    .embed_script = &script,
};

var buf: [256]u8 = undefined;

fn script(raw: heli.ApiPtr) callconv(.c) [*c]const u8 {
    return write(heli.Api.of(raw).optionInt("volume"));
}

fn write(volume: c_int) [*c]const u8 {
    const v: u32 = @intCast(std.math.clamp(volume, 0, 100));
    const s = std.fmt.bufPrintSentinel(&buf, "(function(){{if(location.hostname!='open.spotify.com')return;" ++
        "var M=HTMLMediaElement.prototype,p=M.play;" ++
        "M.play=function(){{this.volume={d}/100;return p.apply(this,arguments)}}}})();", .{v}, 0) catch return null;
    return s.ptr;
}

test "the volume is in the script" {
    const s = std.mem.span(write(100));
    try std.testing.expect(std.mem.indexOf(u8, s, "this.volume=100/100;") != null);
    // What BetterYouTubeEmbeds leaves of the 946 bytes on 2.0.101652.
    try std.testing.expect(s.len < 946 - 690);
}
