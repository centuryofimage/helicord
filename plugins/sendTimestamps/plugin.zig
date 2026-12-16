// SendTimestamps: `12:30` in a message becomes a timestamp everyone sees in their own time zone.
//
// Ported from Vencord: src/plugins/sendTimestamps
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: V, Tyler, Grzesiek11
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
// Not ported yet: the button that opens a date picker, and messages you edit.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "SendTimestamps",
    .description = "Send timestamps easily with a text shortcut: `12:30` or `3:51 PM`, with the backticks, becomes the next time it's that late",
    .authors = heli.authors(&.{ devs.Ven, devs.Tyler, devs.Grzesiek11, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Commands" }),
    .start = &start,
    .edit_message = &editMessage,
};

var api: heli.Api = undefined;

fn start(raw: heli.ApiPtr) callconv(.c) c_int {
    api = .of(raw);
    return 0;
}

fn editMessage(text: [*c]u8, len: usize, room: usize) callconv(.c) usize {
    return replace(text[0..room], len, api.unixTime(), api);
}

fn replace(room: []u8, before: usize, now: i64, clock: anytype) usize {
    var len = before;
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, room[0..len], i, '`')) |from| {
        i = from + 1;
        const time, const end = parse(room[0..len], i) orelse continue;
        var buf: [32]u8 = undefined;
        const stamp = std.fmt.bufPrint(&buf, "<t:{d}:t>", .{next(time, now, clock)}) catch continue;
        const after = len - end;
        if (from + stamp.len + after > room.len) return len;
        @memmove(room[from + stamp.len ..][0..after], room[end..len]);
        @memcpy(room[from..][0..stamp.len], stamp);
        i = from + stamp.len;
        len = i + after;
    }
    return len;
}

/// Minutes since midnight and where it ends, for the rest of `H:MM AM`: one or
/// two digits, two digits, a space or not, and AM or PM or nothing.
fn parse(text: []const u8, start_at: usize) ?struct { i64, usize } {
    const end = std.mem.indexOfScalarPos(u8, text, start_at, '`') orelse return null;
    var s = text[start_at..end];
    const colon = std.mem.indexOfScalar(u8, s, ':') orelse return null;
    if (colon == 0 or colon > 2 or s.len < colon + 3) return null;
    for (s[0..colon]) |c| if (!std.ascii.isDigit(c)) return null;
    for (s[colon + 1 ..][0..2]) |c| if (!std.ascii.isDigit(c)) return null;
    var hour = std.fmt.parseInt(i64, s[0..colon], 10) catch return null;
    const minute = std.fmt.parseInt(i64, s[colon + 1 ..][0..2], 10) catch return null;
    s = s[colon + 3 ..];
    if (s.len > 0 and s[0] == ' ') s = s[1..];
    if (minute > 59 or hour > 24 or (hour == 24 and minute > 0)) return null;
    if (s.len > 0) {
        const pm = std.ascii.eqlIgnoreCase(s, "pm");
        if ((!pm and !std.ascii.eqlIgnoreCase(s, "am")) or hour > 12) return null;
        hour = @mod(hour, 12) + @as(i64, if (pm) 12 else 0);
    }
    return .{ hour * 60 + minute, end + 1 };
}

/// The next time it's that late here.
fn next(minutes: i64, now: i64, clock: anytype) i64 {
    const day = 24 * 60 * 60;
    const local = now + clock.localOffset(now);
    var wanted = local - @mod(local, day) + minutes * 60;
    if (wanted < local) wanted += day;
    // The clock may change before then: take the offset that's right there.
    const guess = wanted - clock.localOffset(now);
    return wanted - clock.localOffset(guess);
}

const TestClock = struct {
    /// Goes from +1 h to +2 h here.
    const change = 1_000_000;

    fn localOffset(_: TestClock, at: i64) i64 {
        return if (at < change) 3600 else 7200;
    }
};

fn expectReplaced(expected: []const u8, text: []const u8, now: i64) !void {
    var buf: [200]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    try std.testing.expectEqualStrings(expected, buf[0..replace(&buf, text.len, now, TestClock{})]);
}

test "times become timestamps" {
    const noon = 11 * 3600; // 12:00 at +1
    try expectReplaced("at <t:41400:t>!", "at `12:30`!", noon);
    try expectReplaced("<t:39600:t>", "`12:00`", noon);
    // Earlier than now is tomorrow.
    try expectReplaced("<t:122400:t>", "`11:00`", noon);
    try expectReplaced("<t:50400:t> <t:82800:t>", "`3:00pm` `12:00 AM`", noon);
    try expectReplaced("<t:40380:t>", "`0:13PM`", noon);
    try expectReplaced("<t:82800:t>", "`24:00`", noon);
}

test "other code stays" {
    for ([_][]const u8{ "`1:2`", "`25:00`", "`12:60`", "`13:00 PM`", "`a:30`", "12:30", "`12:30", "`12:30 xm`", "``", "`123:00`" }) |s|
        try expectReplaced(s, s, 0);
}

test "a clock change before then counts" {
    // 13:46:40 + 1 h on day 11; asked for 20:00, which is after the change.
    const now = TestClock.change - 100;
    const at = next(20 * 60, now, TestClock{});
    try std.testing.expectEqual(20 * 3600, @mod(at + 7200, 86400));
}

test "a full message isn't overrun" {
    var buf = "`12:30`".*;
    try std.testing.expectEqual(buf.len, replace(&buf, buf.len, 0, TestClock{}));
    try std.testing.expectEqualStrings("`12:30`", &buf);
}
