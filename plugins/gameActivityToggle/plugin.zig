// GameActivityToggle: a button next to mute and deafen that turns game
// activity sharing ("Share my activity") on and off.
//
// Ported from Equicord: src/plugins/gameActivityToggle
// (https://github.com/Equicord/Equicord, commit 09159f4389993358e59238000783df574d0d1f45),
// which comes from Vencord.
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: Nuckyz, RuukuLada
// Woycord port: the Woycord contributors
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
// Not ported yet: the right-click Spotify menu, the tooltip, the old-icon
// option and the Equicord Toolbox location.

const woy = @import("woycord");
const devs = @import("devs");

pub const plugin: woy.Plugin = .{
    .api_version = woy.api_version,
    .name = "GameActivityToggle",
    .description = "A button next to mute and deafen that toggles sharing your game activity.",
    .authors = woy.authors(&.{ devs.Nuckyz, devs.RuukuLada }),
    .tags = woy.tags(&.{ "Activity", "Shortcuts" }),
    .start = &start,
};

const setting = "status.show_current_game";
const size = 32.0;

/// A game controller, 20 x 12.
const controller = [_]*const [20]u8{
    "....############....",
    "..################..",
    ".##################.",
    ".####.#############.",
    ".####.########.####.",
    ".##.....###########.",
    ".####.##########.##.",
    ".####.#############.",
    ".##################.",
    ".######......######.",
    ".#####........#####.",
    "..###..........###..",
};

fn draw(_: ?*anyopaque, raw: woy.ApiPtr, self: ?*woy.Element, d: ?*woy.Draw) callconv(.c) void {
    const api = woy.Api.of(raw);
    const sharing = api.getUserSetting(setting) orelse true;
    const hover = api.hovered(self);
    if (hover) api.rect(d, 0, 0, size, size, api.themeColor(.hover_bg), 8);

    const danger = api.themeColor(.danger);
    const c = if (!sharing) danger else api.themeColor(if (hover) .icon_hover else .icon);
    const ox = (size - 20) / 2;
    const oy = (size - @as(f32, controller.len)) / 2;
    for (controller, 0..) |row, y| {
        // Runs of '#' become one rect each.
        var x: usize = 0;
        while (x < row.len) {
            if (row[x] != '#') {
                x += 1;
                continue;
            }
            const start_x = x;
            while (x < row.len and row[x] == '#') x += 1;
            api.rect(d, ox + @as(f32, @floatFromInt(start_x)), oy + @as(f32, @floatFromInt(y)), @floatFromInt(x - start_x), 1, c, 0);
        }
    }
    if (!sharing) {
        // A slash from top right to bottom left.
        for (0..11) |i| {
            const f: f32 = @floatFromInt(i);
            api.rect(d, 25 - 2 * f, 5 + 2 * f, 2, 2, danger, 0);
        }
    }
}

fn click(_: ?*anyopaque, raw: woy.ApiPtr, _: ?*woy.Element) callconv(.c) void {
    const api = woy.Api.of(raw);
    const sharing = api.getUserSetting(setting) orelse {
        api.log("activity sharing setting not available yet");
        return;
    };
    if (!api.setUserSetting(setting, !sharing)) {
        api.log("could not change activity sharing");
        return;
    }
    api.log(if (sharing) "activity sharing off" else "activity sharing on");
    api.redraw();
}

fn start(raw: woy.ApiPtr) callconv(.c) c_int {
    const api = woy.Api.of(raw);
    const button: woy.ElementDesc = .{
        .width = size,
        .height = size,
        .draw = &draw,
        .click = &click,
    };
    return if (api.addElement("user_area", &button) != null) 0 else 1;
}
