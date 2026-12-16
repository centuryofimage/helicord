//! Scripts in the pages of embedded players (YouTube, TikTok, Twitch).
//!
//! Discord shows those in a browser (CEF) that runs in other processes, where
//! Helicord isn't loaded. But this one says which script each page runs before
//! its own: a constant in the exe, which only reports to Discord's log when a
//! video refuses to play. While a plugin has a script of its own, that goes in
//! its place, so it can't be longer. A page that's already open keeps what it has.

const std = @import("std");
const os = @import("os");
const builds = @import("builds.zig");
const log = @import("log.zig");
const thread = @import("thread.zig");

const longest = 4096;
var original: [longest]u8 = undefined;
var len: usize = 0;
var place: usize = 0;
var changed = false;

pub fn start(_: thread.Ui, b: *const builds.Build, at: *const fn (u64) usize) void {
    const n: usize = @intCast(b.embeds.page_script_len.value);
    const p = at(b.embeds.page_script.va);
    if (n > longest or os.readableRegion(p, n) == null or !looksRight(@as([*]const u8, @ptrFromInt(p))[0..n]))
        return log.info("embeds: embeds.page_script isn't where it should be, plugins can't change embedded players", .{});
    @memcpy(original[0..n], @as([*]const u8, @ptrFromInt(p))[0..n]);
    place = p;
    len = n;
}

/// One whole function that calls itself.
fn looksRight(s: []const u8) bool {
    return std.mem.startsWith(u8, s, "(function () {\n") and std.mem.endsWith(u8, s, "\n})();") and
        std.mem.count(u8, s, "\n})();") == 1;
}

/// How long a script can be; 0 if this doesn't work here.
pub fn room() usize {
    return len;
}

/// For pages opened from now on; empty for Discord's own.
pub fn set(_: thread.Ui, script: []const u8) void {
    if (len == 0 or script.len > len or (script.len == 0 and !changed)) return;
    var text: [longest]u8 = original;
    if (script.len > 0) {
        @memcpy(text[0..script.len], script);
        @memset(text[script.len..len], ' ');
    }
    if (!os.writeConstant(place, text[0..len])) return log.info("embeds: couldn't change embeds.page_script", .{});
    changed = script.len > 0;
}

test "a script takes the place of Discord's and gives it back" {
    const on_ui = thread.forTest();
    defer thread.started();
    const S = struct {
        const discords = "(function () {\n  var a = 1;\n})();";
        var b: builds.Build = .{};
        fn at(va: u64) usize {
            return @intCast(va);
        }
    };
    const page = try std.testing.allocator.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), std.heap.pageSize());
    defer std.testing.allocator.free(page);
    @memset(page, '!');
    @memcpy(page[0..S.discords.len], S.discords);
    S.b.embeds = .{ .page_script = .{ .va = @intFromPtr(page.ptr) }, .page_script_len = .{ .value = S.discords.len - 1 } };
    start(on_ui, &S.b, &S.at);
    try std.testing.expectEqual(0, room());
    S.b.embeds.page_script_len.value = S.discords.len;
    start(on_ui, &S.b, &S.at);
    defer len = 0;
    set(on_ui, "f()");
    try std.testing.expectEqualStrings("f()", std.mem.trimEnd(u8, page[0..S.discords.len], " "));
    try std.testing.expectEqual('!', page[S.discords.len]);
    set(on_ui, "");
    try std.testing.expectEqualStrings(S.discords, page[0..S.discords.len]);
}
