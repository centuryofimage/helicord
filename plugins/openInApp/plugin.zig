// OpenInApp: links to Spotify, Steam and others open in their apps.
//
// Ported from Vencord: src/plugins/openInApp
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: Ven, surgedevs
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
// Not ported: short links (spotify.link, s.team), which Vencord looks up over
// the network first. A link whose app isn't installed opens in the browser.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "OpenInApp",
    .description = "Open links in their respective apps instead of your browser",
    .authors = heli.authors(&.{ devs.Ven, devs.surgedevs, devs.bep }),
    .tags = heli.tags(&.{"Utility"}),
    .options = heli.options(&.{
        heli.boolOption("spotify", "Open Spotify links in the Spotify app", true),
        heli.boolOption("steam", "Open Steam links in the Steam app", true),
        heli.boolOption("epic", "Open Epic Games links in the Epic Games Launcher", true),
        heli.boolOption("tidal", "Open Tidal links in the Tidal app", true),
        heli.boolOption("itunes", "Open Apple Music links in the iTunes app", true),
    }),
    .start = &start,
    .options_changed = &optionsChanged,
    .opens_link = &opensLink,
};

const App = enum { spotify, steam, epic, tidal, itunes };
var on: [@typeInfo(App).@"enum".field_names.len]std.atomic.Value(bool) = @splat(.init(true));
var api: heli.Api = undefined;

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    api = heli.Api.of(raw);
    return 0;
}

fn optionsChanged(raw: heli.ApiPtr) callconv(.c) void {
    inline for (@typeInfo(App).@"enum".field_names, &on) |name, *o| o.store(heli.Api.of(raw).optionBool(name), .monotonic);
}

fn opensLink(url: [*c]const u8, len: usize) callconv(.c) c_int {
    var buf: [1024]u8 = undefined;
    const found = translate(&buf, url[0..len]) orelse return 0;
    if (!on[@backingInt(found.app)].load(.monotonic)) return 0;
    return @intFromBool(api.openUrl(found.url));
}

const Link = struct { app: App, url: [:0]const u8 };

/// The app's own address for a web page of its site.
fn translate(buf: []u8, url: []const u8) ?Link {
    const address = after(url, "https://") orelse return null;
    const slash = std.mem.indexOfScalar(u8, address, '/') orelse return null;
    const host = address[0..slash];
    const path = address[slash + 1 ..];
    if (path.len == 0) return null;
    if (is(host, &.{"open.spotify.com"})) {
        const kind, const id = split(withoutLanguage(path)) orelse return null;
        if (!is(kind, &.{ "track", "album", "artist", "playlist", "user", "episode", "prerelease" })) return null;
        return link(buf, .spotify, "spotify://{s}/{s}", .{ kind, id });
    }
    if (is(host, &.{ "steamcommunity.com", "help.steampowered.com", "store.steampowered.com" }))
        return link(buf, .steam, "steam://openurl/{s}", .{url});
    if (is(host, &.{"store.epicgames.com"}))
        return link(buf, .epic, "com.epicgames.launcher://store/{s}", .{path});
    if (is(host, &.{ "tidal.com", "listen.tidal.com" })) {
        const kind, const rest = split(after(path, "browse/") orelse path) orelse return null;
        if (!is(kind, &.{ "track", "album", "artist", "playlist", "user", "video", "mix" })) return null;
        const id = rest[0 .. std.mem.indexOfNone(u8, rest, "0123456789abcdef-") orelse rest.len];
        if (id.len == 0) return null;
        return link(buf, .tidal, "tidal://{s}/{s}", .{ kind, id });
    }
    if (is(host, &.{ "music.apple.com", "geo.music.apple.com" })) {
        const in_country = path.len > 3 and path[2] == '/' and std.ascii.isLower(path[0]) and std.ascii.isLower(path[1]);
        const kind, const rest = split(if (in_country) path[3..] else path) orelse return null;
        if (!is(kind, &.{ "album", "artist", "playlist", "song", "curator" })) return null;
        var parts = std.mem.splitScalar(u8, rest[0 .. std.mem.indexOfAny(u8, rest, "?#") orelse rest.len], '/');
        const name = parts.first();
        if (name.len == 0) return null;
        const id = parts.next() orelse "";
        if (id.len == 0) return link(buf, .itunes, "itunes://music.apple.com/us/{s}/{s}", .{ kind, name });
        return link(buf, .itunes, "itunes://music.apple.com/us/{s}/{s}/{s}", .{ kind, name, id });
    }
    return null;
}

fn link(buf: []u8, app: App, comptime fmt: []const u8, args: anytype) ?Link {
    return .{ .app = app, .url = std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch return null };
}

fn after(s: []const u8, start_of: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, s, start_of)) s[start_of.len..] else null;
}

/// "intl-de/track/..." is the same as "track/...".
fn withoutLanguage(path: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, path, "intl-") and path.len > 8 and path[7] == '/') path[8..] else path;
}

fn split(path: []const u8) ?struct { []const u8, []const u8 } {
    const at = std.mem.indexOfScalar(u8, path, '/') orelse return null;
    return if (at + 1 == path.len) null else .{ path[0..at], path[at + 1 ..] };
}

fn is(s: []const u8, any: []const []const u8) bool {
    for (any) |a| if (std.mem.eql(u8, s, a)) return true;
    return false;
}

test "links" {
    const cases = [_][2][]const u8{
        .{ "https://open.spotify.com/track/4PTG3Z6ehGkBFwjybzWkR8?si=1", "spotify://track/4PTG3Z6ehGkBFwjybzWkR8?si=1" },
        .{ "https://open.spotify.com/intl-de/album/1", "spotify://album/1" },
        .{ "https://store.steampowered.com/app/620/", "steam://openurl/https://store.steampowered.com/app/620/" },
        .{ "https://store.epicgames.com/en-US/p/a", "com.epicgames.launcher://store/en-US/p/a" },
        .{ "https://tidal.com/browse/track/123?u", "tidal://track/123" },
        .{ "https://music.apple.com/de/album/some-name/1440?i=2", "itunes://music.apple.com/us/album/some-name/1440" },
        .{ "https://geo.music.apple.com/artist/name", "itunes://music.apple.com/us/artist/name" },
    };
    var buf: [1024]u8 = undefined;
    for (cases) |c| try std.testing.expectEqualStrings(c[1], translate(&buf, c[0]).?.url);
    for ([_][]const u8{
        "https://open.spotify.com/",      "https://open.spotify.com/search/a", "http://store.steampowered.com/app/620",
        "https://evil.example/track/1",   "https://tidal.com/track/",          "https://open.spotify.com.evil.example/track/1",
        "https://music.apple.com/browse", "steam://run/1",
    }) |url| try std.testing.expectEqual(null, translate(&buf, url));
}
