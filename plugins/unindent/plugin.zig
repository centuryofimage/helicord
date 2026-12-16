// Unindent: takes the indentation all lines share out of code blocks you send.
//
// Ported from Vencord: src/plugins/unindent
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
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
// Not ported yet: code blocks in other people's messages, and messages you edit.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "Unindent",
    .description = "Trims leading indentation from codeblocks you send",
    .authors = heli.authors(&.{ devs.Ven, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Utility" }),
    .edit_message = &editMessage,
};

fn editMessage(text: [*c]u8, len: usize, _: usize) callconv(.c) usize {
    return unindentAll(text[0..len]);
}

const fence = "```";

fn unindentAll(text: []u8) usize {
    var len = text.len;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, text[0..len], i, fence)) |open| {
        const close = std.mem.indexOfPos(u8, text[0..len], open + fence.len, fence) orelse break;
        i = close + fence.len;
        // Nothing to do for a block on one line. The first line has the
        // opening and maybe a language.
        const first = (std.mem.indexOfScalar(u8, text[open..close], '\n') orelse continue) + open + 1;
        const kept = unindent(text[first..close]);
        const removed = close - first - kept;
        if (removed == 0) continue;
        @memmove(text[first + kept .. len - removed], text[close..len]);
        len -= removed;
        i -= removed;
    }
    return len;
}

/// Discord sends spaces for tabs, so only those count. Lines with nothing else
/// on them don't, and lose what they have of it. Returns the new length.
fn unindent(block: []u8) usize {
    var least: usize = std.math.maxInt(usize);
    var lines = std.mem.splitScalar(u8, block, '\n');
    while (lines.next()) |line| {
        const n = std.mem.indexOfNone(u8, line, " ") orelse continue;
        least = @min(least, n);
    }
    if (least == 0 or least == std.math.maxInt(usize)) return block.len;
    var to: usize = 0;
    var from: usize = 0;
    while (true) {
        const end = std.mem.indexOfScalarPos(u8, block, from, '\n') orelse block.len;
        const spaces = std.mem.indexOfNone(u8, block[from..end], " ") orelse end - from;
        const rest = block[from + @min(spaces, least) .. end];
        @memmove(block[to..][0..rest.len], rest);
        to += rest.len;
        if (end == block.len) return to;
        block[to] = '\n';
        to += 1;
        from = end + 1;
    }
}

fn expectUnindented(expected: []const u8, text: []const u8) !void {
    var buf: [200]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    try std.testing.expectEqualStrings(expected, buf[0..unindentAll(buf[0..text.len])]);
}

test "code blocks" {
    try expectUnindented("```zig\na\n  b\n```", "```zig\n    a\n      b\n```");
    try expectUnindented("x ```\na\n\nb``` y ```\nc\n``` z", "x ```\n  a\n\n  b``` y ```\n c\n``` z");
    try expectUnindented("```\n  a\nb\n```", "```\n  a\nb\n```");
    try expectUnindented("```  a```", "```  a```");
    try expectUnindented("  no block", "  no block");
    try expectUnindented("```\n  open", "```\n  open");
}
