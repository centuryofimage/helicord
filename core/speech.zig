//! Text that plugins want said aloud, with the system's own voices.
//!
//! Saying something can take as long as it lasts, so it's done on a thread,
//! which is only there while there's something to say.

const std = @import("std");
const os = @import("os");
const log = @import("log.zig");

const Item = struct {
    text: [400]u8 = undefined,
    text_len: usize,
    voice: [100]u8 = undefined,
    voice_len: usize,
    volume: f32,
    rate: f32,
};

/// More than this waiting is a busy call, and old news by the time it's said.
var waiting: [8]Item = undefined;
var first: usize = 0;
var count: usize = 0;
var running = false;
/// Held for a copy at most.
var held: std.atomic.Value(bool) = .init(false);

fn lock() void {
    while (held.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlock() void {
    held.store(false, .release);
}

/// From any thread. False if it won't be said.
pub fn say(speech: os.Speech) bool {
    var item: Item = .{ .text_len = speech.text.len, .voice_len = speech.voice.len, .volume = speech.volume, .rate = speech.rate };
    if (speech.text.len == 0 or speech.text.len > item.text.len or speech.voice.len > item.voice.len) return false;
    @memcpy(item.text[0..speech.text.len], speech.text);
    @memcpy(item.voice[0..speech.voice.len], speech.voice);
    const start = blk: {
        lock();
        defer unlock();
        if (count == waiting.len) return false;
        waiting[(first + count) % waiting.len] = item;
        count += 1;
        defer running = true;
        break :blk !running;
    };
    if (!start) return true;
    // Not smaller: on Linux, Discord's thread-local data has to fit in it too.
    const t = std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{}) catch {
        drop();
        return false;
    };
    t.detach();
    return true;
}

fn drop() void {
    lock();
    defer unlock();
    count = 0;
    running = false;
}

fn next() ?Item {
    lock();
    defer unlock();
    if (count == 0) {
        running = false;
        return null;
    }
    defer {
        first = (first + 1) % waiting.len;
        count -= 1;
    }
    return waiting[first];
}

var said_why = false;

fn run() void {
    os.nameThread("helicord-speech");
    const speaker = os.Speaker.open() orelse {
        if (!said_why) log.info("speech: this system has no voices we can use", .{});
        said_why = true;
        return drop();
    };
    defer speaker.close();
    while (next()) |item| {
        const ok = speaker.say(.{ .text = item.text[0..item.text_len], .voice = item.voice[0..item.voice_len], .volume = item.volume, .rate = item.rate });
        if (!ok and !said_why) {
            said_why = true;
            log.info("speech: the system refused to say something", .{});
        }
    }
}

test "in order, and no more than fits" {
    // As if the thread were busy.
    running = true;
    defer drop();
    for (0..waiting.len) |i| try std.testing.expect(say(.{ .text = &.{'a' + @as(u8, @intCast(i))} }));
    try std.testing.expect(!say(.{ .text = "more" }));
    for (0..waiting.len) |i| {
        const item = next().?;
        try std.testing.expectEqual('a' + i, item.text[0]);
    }
    try std.testing.expectEqual(null, next());
    try std.testing.expect(!running);
    try std.testing.expect(!say(.{ .text = "" }));
}
