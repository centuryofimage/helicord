// BetterYouTubeEmbeds: YouTube videos in Discord without ads or blocks.
//
// Ported from Vencord: src/plugins/betterYoutubeEmbeds.desktop
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2026 Vendicated and contributors
// Original authors: coolelectronics, ImLvna, V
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
    .name = "BetterYouTubeEmbeds",
    .description = "Block ads & bypass UMG blocks",
    .authors = heli.authors(&.{ devs.coolelectronics, devs.ImLvna, devs.Ven, devs.bep }),
    .tags = heli.tags(&.{ "Media", "Utility", "YoutubeAdblock", "FixYoutubeEmbeds" }),
    .options = heli.options(&.{
        heli.boolOption("fixBlockedEmbeds", "Restore videos blocked from displaying in Discord, for example by UMG", true),
        heli.boolOption("blockAds", "Block ads in YouTube embeds", true),
    }),
    .embed_script = &script,
};

fn script(raw: heli.ApiPtr) callconv(.c) [*c]const u8 {
    const api = heli.Api.of(raw);
    const fix = api.optionBool("fixBlockedEmbeds");
    if (api.optionBool("blockAds")) return if (fix) head ++ block_ads ++ fix_blocked ++ tail else head ++ block_ads ++ tail;
    return if (fix) head ++ fix_blocked ++ tail else null;
}

const head = "(function(){var L=location,h=L.hostname;if(!/(^|\\.)youtube(-nocookie)?\\.com$/.test(h))return;";
const tail = "})();";

/// What Vencord's playerFilter.js is for, done differently. It takes the ads out
/// of the player's data when that comes by fetch and has them at the top. Half
/// the time it comes by XMLHttpRequest, or with everything one level down. All
/// of it goes through JSON.parse, so rename the fields there, at any depth.
const block_ads =
    "var P=JSON.parse,R=Response.prototype;" ++
    "JSON.parse=function(s,r){return P(typeof s=='string'?s.replace(/(adPlacements|playerAds|adSlots)(?=\\\\?\":)/g,'_'):s,r)};" ++
    "R.json=async function(){return JSON.parse(await this.text())};";

/// Vencord's recoverEmbed.js: youtube-nocookie.com shows most videos that
/// youtube.com blocks. It may want one reload, but only right after the switch,
/// or it would reload forever.
const fix_blocked =
    "addEventListener('load',()=>{try{" ++
    "var s=JSON.parse(ytcfg.get('PLAYER_VARS').embedded_player_response).previewPlayabilityStatus," ++
    "d=/_IDENTITY_DENIED$/.test(s.errorCode);" ++
    "if(/-/.test(h))d&&/^https:..www.youtube.com/.test(document.referrer)&&L.reload();" ++
    "else if(d||s.status=='UNPLAYABLE'&&/emb_err_woyt/.test(JSON.stringify(s)))L.hostname='www.youtube-nocookie.com'" ++
    "}catch{}});";

test "both parts fit in the place of Discord's script" {
    // 946 bytes on 2.0.101652, and the core adds a line break.
    try std.testing.expect((head ++ block_ads ++ fix_blocked ++ tail).len < 946);
}
