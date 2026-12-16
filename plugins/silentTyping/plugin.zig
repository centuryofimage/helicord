// SilentTyping: others don't see that you're typing.
//
// Ported from Vencord: src/plugins/silentTyping
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: V, rini, Im_Banana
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
// Not ported yet: the item in the message box's context menu and the
// /silenttype command.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "SilentTyping",
    .description = "Hide that you are typing",
    .authors = heli.authors(&.{ devs.Ven, devs.Rini, devs.ImBanana, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Privacy" }),
    .options = heli.options(&.{
        heli.boolOption("showIcon", "Show an icon for toggling the plugin", false),
        heli.boolOption("isEnabled", "Toggle functionality", true),
        heli.stringOption("showTypingIn", "Comma-separated list of channel IDs to always show typing in", ""),
    }),
    .typing = &typing,
    .start = &start,
};

fn typing(raw: heli.ApiPtr, channel: u64) callconv(.c) c_int {
    const api = heli.Api.of(raw);
    return @intFromBool(api.optionBool("isEnabled") and !lists(api.optionString("showTypingIn"), channel));
}

fn lists(ids: []const u8, channel: u64) bool {
    var it = std.mem.tokenizeAny(u8, ids, ", ");
    while (it.next()) |s| if (channel != 0 and heli.id(s) == channel) return true;
    return false;
}

// Vencord's icon: a keyboard, in a 24 x 24 box that it draws 1.2 times larger.
const keyboard = "<path transform=\"translate(2, 3)\" d=\"M18.333 15.556H1.667a1.667 1.667 0 0 1 -1.667 -1.667v-10a1.667 1.667 0 0 1 1.667 -1.667h16.667a1.667 1.667 0 0 1 1.667 1.667v10a1.667 1.667 0 0 1 -1.667 1.667M4.444 6.25V4.861a0.417 0.417 0 0 0 -0.417 -0.417H2.639a0.417 0.417 0 0 0 -0.417 0.417V6.25a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V4.861a0.417 0.417 0 0 0 -0.417 -0.417H5.973a0.417 0.417 0 0 0 -0.417 0.417V6.25a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V4.861a0.417 0.417 0 0 0 -0.417 -0.417h-1.389a0.417 0.417 0 0 0 -0.417 0.417V6.25a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V4.861a0.417 0.417 0 0 0 -0.417 -0.417h-1.389a0.417 0.417 0 0 0 -0.417 0.417V6.25a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V4.861a0.417 0.417 0 0 0 -0.417 -0.417h-1.389a0.417 0.417 0 0 0 -0.417 0.417V6.25a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m-11.667 3.333V8.194a0.417 0.417 0 0 0 -0.417 -0.417H4.306a0.417 0.417 0 0 0 -0.417 0.417V9.583a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V8.194a0.417 0.417 0 0 0 -0.417 -0.417H7.639a0.417 0.417 0 0 0 -0.417 0.417V9.583a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V8.194a0.417 0.417 0 0 0 -0.417 -0.417h-1.389a0.417 0.417 0 0 0 -0.417 0.417V9.583a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m3.333 0V8.194a0.417 0.417 0 0 0 -0.417 -0.417h-1.389a0.417 0.417 0 0 0 -0.417 0.417V9.583a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m-11.667 3.333v-1.389a0.417 0.417 0 0 0 -0.417 -0.417H2.639a0.417 0.417 0 0 0 -0.417 0.417V12.917a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417m10 0v-1.389a0.417 0.417 0 0 0 -0.417 -0.417H5.973a0.417 0.417 0 0 0 -0.417 0.417V12.917a0.417 0.417 0 0 0 0.417 0.417h8.056a0.417 0.417 0 0 0 0.417 -0.417m3.333 0v-1.389a0.417 0.417 0 0 0 -0.417 -0.417h-1.389a0.417 0.417 0 0 0 -0.417 0.417V12.917a0.417 0.417 0 0 0 0.417 0.417h1.389a0.417 0.417 0 0 0 0.417 -0.417\"/>";
const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">";
const icon = head ++ keyboard ++ "</svg>";
// With a gap for the slash, which is drawn in red over it.
const icon_cut = head ++ "<mask id=\"m\"><path fill=\"#fff\" d=\"M0 0h24v24H0Z\"/>" ++
    "<path stroke=\"#000\" stroke-width=\"5.99\" d=\"M0 24 24 0\"/></mask><g mask=\"url(#m)\">" ++ keyboard ++ "</g></svg>";
const slash = head ++ "<path d=\"m21.178 1.707 1.414 1.414L4.121 21.593l-1.414-1.415Z\"/></svg>";

const size = 32;
const icon_size = 24;

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, _: u64, width: [*c]f32, height: [*c]f32) callconv(.c) c_int {
    width.* = size;
    height.* = size;
    return @intFromBool(heli.Api.of(raw).optionBool("showIcon"));
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const hover = api.hovered(self);
    if (hover) api.rect(d, 0, 0, size, size, api.themeColor(.hover_bg), 8);
    const color = api.themeColor(if (hover) .icon_hover else .icon);
    const at = (size - icon_size) / 2;
    if (api.optionBool("isEnabled")) {
        api.svg(d, at, at, icon_size, icon_size, icon_cut, color);
        api.svg(d, at, at, icon_size, icon_size, slash, api.themeColor(.danger));
    } else api.svg(d, at, at, icon_size, icon_size, icon, color);
}

fn tooltip(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element, tip: [*c]heli.Tooltip) callconv(.c) c_int {
    heli.setTooltip(tip, "{s} Silent Typing", .{if (heli.Api.of(raw).optionBool("isEnabled")) "Disable" else "Enable"});
    return 1;
}

fn click(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element) callconv(.c) void {
    const api = heli.Api.of(raw);
    api.setOptionBool("isEnabled", !api.optionBool("isEnabled"));
    api.redraw();
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const button: heli.ElementDesc = .{ .measure = &measure, .draw = &draw, .click = &click, .tooltip = &tooltip };
    // Typing is hidden with or without the button.
    if (heli.Api.of(raw).addElement("composer_buttons", &button) == null) heli.Api.of(raw).log("no place for the button");
    return 0;
}

test "channels that always show typing" {
    try std.testing.expect(lists("12, 34,56", 34));
    try std.testing.expect(lists("56", 56));
    try std.testing.expect(!lists("123", 12));
    try std.testing.expect(!lists("", 0));
    try std.testing.expect(!lists("abc", 0));
}
