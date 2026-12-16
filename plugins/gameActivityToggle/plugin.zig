// GameActivityToggle: a button next to mute and deafen that turns game
// activity sharing ("Share my activity") on and off.
//
// Ported from Equicord: src/plugins/gameActivityToggle
// (https://github.com/Equicord/Equicord, commit 09159f4389993358e59238000783df574d0d1f45),
// which comes from Vencord.
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: Nuckyz, RuukuLada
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
// Not ported yet: the right-click Spotify menu, the old-icon option and the Equicord Toolbox location.

const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "GameActivityToggle",
    .description = "A button next to mute and deafen that toggles sharing your game activity.",
    .authors = heli.authors(&.{ devs.Nuckyz, devs.RuukuLada, devs.bep }),
    .tags = heli.tags(&.{ "Activity", "Shortcuts" }),
    .start = &start,
    .enabled_by_default = 1,
};

const setting = "status.show_current_game";
const size = 32.0;

// Equicord's icon (the new style), 24 x 24.
const controller_path = "M3.06 20.4q-1.53 0-2.37-1.065T.06 16.74l1.26-9q.27-1.8 1.605-2.97T6.06 3.6h11.88q1.8 0 3.135 1.17t1.605 2.97l1.26 9q.21 1.53-.63 2.595T20.94 20.4q-.63 0-1.17-.225T18.78 19.5l-2.7-2.7H7.92l-2.7 2.7q-.45.45-.99.675t-1.17.225Zm14.94-7.2q.51 0 .855-.345T19.2 12q0-.51-.345-.855T18 10.8q-.51 0-.855.345T16.8 12q0 .51.345 .855T18 13.2Zm-2.4-3.6q.51 0 .855-.345T16.8 8.4q0-.51-.345-.855T15.6 7.2q-.51 0-.855.345T14.4 8.4q0 .51.345 .855T15.6 9.6ZM6.9 13.2h1.8v-2.1h2.1v-1.8h-2.1v-2.1h-1.8v2.1h-2.1v1.8h2.1v2.1Z";

const icon_on =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">" ++
    "<path d=\"" ++ controller_path ++ "\"/></svg>";

// Sharing off: the controller with a gap cut along a slash, and the slash.
// All of it is drawn red, so it's one SVG.
const icon_off =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">" ++
    "<mask id=\"m\"><rect fill=\"white\" x=\"0\" y=\"0\" width=\"24\" height=\"24\"/>" ++
    "<path fill=\"black\" d=\"M23.27 4.73 19.27 .73 -.27 20.27 3.73 24.27Z\"/></mask>" ++
    "<path mask=\"url(#m)\" d=\"" ++ controller_path ++ "\"/>" ++
    "<path d=\"M22.7 2.7a1 1 0 0 0-1.4-1.4l-20 20a1 1 0 1 0 1.4 1.4Z\"/></svg>";

const icon_size = 20.0;

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const sharing = api.getUserSetting(setting) orelse true;
    const hover = api.hovered(self);
    if (hover) api.rect(d, 0, 0, size, size, api.themeColor(.hover_bg), 8);

    const at = (size - icon_size) / 2;
    if (sharing) {
        api.svg(d, at, at, icon_size, icon_size, icon_on, api.themeColor(if (hover) .icon_hover else .icon));
    } else {
        api.svg(d, at, at, icon_size, icon_size, icon_off, api.themeColor(.danger));
    }
}

fn tooltip(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, tip: [*c]heli.Tooltip) callconv(.c) c_int {
    const sharing = heli.Api.of(raw).getUserSetting(setting) orelse return 0;
    heli.setTooltip(tip, "{s} Game Activity", .{if (sharing) "Disable" else "Enable"});
    return 1;
}

fn click(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element) callconv(.c) void {
    const api = heli.Api.of(raw);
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

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const api = heli.Api.of(raw);
    const button: heli.ElementDesc = .{
        .width = size,
        .height = size,
        .draw = &draw,
        .click = &click,
        .tooltip = &tooltip,
    };
    return if (api.addElement("user_area", &button) != null) 0 else 1;
}
