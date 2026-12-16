//! Discord's own sounds (messages, mute, joining a call), with plugins asked
//! about each before it plays.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");

/// `play(name, name_len, &samples, volume, wanted, _, _, _)`. It owns the
/// samples, and frees them itself when the sound isn't wanted, which makes
/// that the way to skip one. Discord's volume is already in `volume`.
const Play = fn (name: usize, name_len: usize, samples: usize, volume: f32, wanted: usize, a5: usize, a6: usize, a7: usize) callconv(.c) void;

/// Changes the volume; false to not play it at all. On any thread.
pub const Ask = fn (name: []const u8, volume: *f32) bool;

var play: *const Play = undefined;
var ask: *const Ask = undefined;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, f: *const Ask) void {
    if (!b.sound.play.known()) return;
    ask = f;
    const target = at(b.sound.play.va);
    play = @ptrFromInt(target);
    if (hook.replace(target, @ptrCast(&onPlay))) |original| {
        play = @ptrFromInt(original);
    } else |_| log.info("sounds: could not hook sound.play, plugins can't change sounds", .{});
}

/// Far longer than any of their names.
const longest = 128;

fn onPlay(name: usize, name_len: usize, samples: usize, before: f32, wanted: usize, a5: usize, a6: usize, a7: usize) callconv(.c) void {
    var volume = before;
    var wants = wanted;
    // Only the low byte is the bool.
    if (wanted & 1 != 0 and name_len != 0 and name_len <= longest) {
        mem.forget();
        if (mem.readable(name, name_len) and !ask(@as([*]const u8, @ptrFromInt(name))[0..name_len], &volume)) wants = 0;
        if (!(volume >= 0)) volume = before;
    }
    play(name, name_len, samples, volume, wants, a5, a6, a7);
}

test "plugins change the volume or skip the sound" {
    const t = struct {
        var volume: f32 = 0;
        var wanted: usize = 0;
        fn played(_: usize, _: usize, _: usize, v: f32, w: usize, _: usize, _: usize, _: usize) callconv(.c) void {
            volume = v;
            wanted = w;
        }
        fn half(name: []const u8, v: *f32) bool {
            v.* *= 0.5;
            return !std.mem.eql(u8, name, "mute");
        }
    };
    play = &t.played;
    ask = &t.half;
    onPlay(@intFromPtr("message1"), 8, 0, 0.8, 1, 0, 0, 0);
    try std.testing.expectEqual(0.4, t.volume);
    try std.testing.expectEqual(1, t.wanted);
    onPlay(@intFromPtr("mute"), 4, 0, 0.8, 1, 0, 0, 0);
    try std.testing.expectEqual(0, t.wanted);
}
