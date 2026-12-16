// SilentMessageToggle: a button that sends your messages without notifications.
//
// Ported from Vencord: src/plugins/silentMessageToggle
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: Nuckyz, CatNoir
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
    .name = "SilentMessageToggle",
    .description = "Adds a button to the chat bar to toggle sending a silent message.",
    .authors = heli.authors(&.{ devs.Nuckyz, devs.CatNoir, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Utility" }),
    .options = heli.options(&.{
        heli.boolOption("persistState", "Whether to persist the state of the silent message toggle when changing channels", false),
        heli.boolOption("autoDisable", "Automatically disable the silent message toggle again after sending one", true),
    }),
    .start = &start,
    .options_changed = &optionsChanged,
    .edit_flags = &editFlags,
};

const Flag = std.atomic.Value(bool);
var enabled: Flag = .init(false);
var auto_disable: Flag = .init(true);
/// Where it was turned on.
var channel: u64 = 0;

fn optionsChanged(raw: heli.ApiPtr) callconv(.c) void {
    auto_disable.store(heli.Api.of(raw).optionBool("autoDisable"), .monotonic);
}

fn editFlags(flags: u32) callconv(.c) u32 {
    const silent = 1 << 12;
    const on = if (auto_disable.load(.monotonic)) enabled.swap(false, .monotonic) else enabled.load(.monotonic);
    return if (on) flags | silent else flags;
}

const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">";
const bell = "<path d=\"M18 10.7101C15.1085 9.84957 13 7.17102 13 4c0-.30736.0198-.6101.0582-.907C12.7147 3.03189 12.3611 3 12 3 8.686 3 6 5.686 6 9v5c0 1.657-1.344 3-3 3v1h18v-1c-1.656 0-3-1.343-3-3v-3.2899ZM8.55493 19c.693 1.19 1.96897 2 3.44497 2s2.752-.81 3.445-2H8.55493ZM18.2624 5.50209 21 2.5V1h-4.9651v1.49791h2.4411L16 5.61088V7h5V5.50209h-2.7376Z\"/>";
const icon = head ++ bell ++ "</svg>";
// With a gap for the slash, which is drawn in red over it.
const icon_cut = head ++ "<mask id=\"m\"><path fill=\"#fff\" d=\"M0 0h24v24H0Z\"/>" ++
    "<path stroke=\"#000\" stroke-width=\"5.99\" d=\"M0 24 24 0\"/></mask><g mask=\"url(#m)\">" ++ bell ++ "</g></svg>";
const slash = head ++ "<path d=\"m21.178 1.707 1.414 1.414L4.121 21.593l-1.414-1.415Z\"/></svg>";

const size = 32;
const icon_size = 24;

fn measure(_: ?*anyopaque, raw: heli.ApiPtr, _: u64, width: [*c]f32, height: [*c]f32) callconv(.c) c_int {
    const api = heli.Api.of(raw);
    if (channel != api.currentChannel()) {
        channel = api.currentChannel();
        if (!api.optionBool("persistState")) enabled.store(false, .monotonic);
    }
    width.* = size;
    height.* = size;
    return 1;
}

fn draw(_: ?*anyopaque, raw: heli.ApiPtr, self: ?*heli.Element, d: ?*heli.Draw) callconv(.c) void {
    const api = heli.Api.of(raw);
    const hover = api.hovered(self);
    if (hover) api.rect(d, 0, 0, size, size, api.themeColor(.hover_bg), 8);
    const color = api.themeColor(if (hover) .icon_hover else .icon);
    const at = (size - icon_size) / 2;
    if (enabled.load(.monotonic)) return api.svg(d, at, at, icon_size, icon_size, icon, color);
    api.svg(d, at, at, icon_size, icon_size, icon_cut, color);
    api.svg(d, at, at, icon_size, icon_size, slash, api.themeColor(.danger));
}

fn tooltip(_: ?*anyopaque, _: heli.ApiPtr, _: ?*heli.Element, tip: [*c]heli.Tooltip) callconv(.c) c_int {
    heli.setTooltip(tip, "{s} Silent Message", .{if (enabled.load(.monotonic)) "Disable" else "Enable"});
    return 1;
}

fn click(_: ?*anyopaque, raw: heli.ApiPtr, _: ?*heli.Element) callconv(.c) void {
    enabled.store(!enabled.load(.monotonic), .monotonic);
    heli.Api.of(raw).redraw();
}

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    const button: heli.ElementDesc = .{ .measure = &measure, .draw = &draw, .click = &click, .tooltip = &tooltip };
    return if (heli.Api.of(raw).addElement("composer_buttons", &button) == null) 1 else 0;
}

test "one message, or all of them" {
    enabled.store(true, .monotonic);
    try std.testing.expectEqual(1 << 12 | 1 << 2, editFlags(1 << 2));
    try std.testing.expectEqual(0, editFlags(0));
    auto_disable.store(false, .monotonic);
    enabled.store(true, .monotonic);
    for (0..2) |_| try std.testing.expectEqual(1 << 12, editFlags(0));
}
