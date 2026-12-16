//! What Discord is about to tell others, with plugins asked first.

const std = @import("std");
const os = @import("os");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const mem = @import("mem.zig");
const offsets = @import("offsets.zig");
const thread = @import("thread.zig");

/// `typed(&client, _, channel, text, text_len, _)`: you typed in a channel.
/// It decides whether the typing request is due and sends it, nothing else,
/// so leaving the call out is all that hiding it takes.
const Typed = fn (client: usize, a1: usize, channel: u64, text: usize, text_len: usize, a5: usize) callconv(.c) usize;

pub const Plugins = struct {
    hides_typing: *const fn (on_ui: thread.Ui, channel: u64) bool,
    /// The message box's text changed.
    composing: *const fn (on_ui: thread.Ui, channel: u64, text: []const u8) void,
    /// Changes the first `len` bytes and returns the new length, at most
    /// `room.len`. On a worker thread.
    edit_message: *const fn (room: []u8, len: usize) usize,
    /// The same for its flags.
    edit_flags: *const fn (flags: u32) u32,
};

var typed: *const Typed = undefined;
var plugins: Plugins = undefined;
var text_off: usize = 0;
var flags_off: usize = 0;
var flags_check: offsets.Check = .{ .entry = "client.message_flags", .without = "plugins can't change messages' flags", .misses = 1 };
var text_check: offsets.Check = .{ .entry = "client.message_text", .without = "plugins can't change messages", .misses = 3 };

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, p: Plugins) void {
    plugins = p;
    text_off = b.client.message_text.value;
    flags_off = b.client.message_flags.value;
    if (b.client.typed.known()) {
        const target = at(b.client.typed.va);
        typed = @ptrFromInt(target);
        if (hook.replace(target, @ptrCast(&onTyped))) |original| {
            typed = @ptrFromInt(original);
        } else |_| log.info("outgoing: could not hook client.typed, typing can't be hidden", .{});
    }
    if (b.client.send.known()) hook.attach(at(b.client.send.va), Send) catch
        log.info("outgoing: could not hook client.send, plugins can't change messages", .{});
}

fn onTyped(client: usize, a1: usize, channel: u64, text: usize, text_len: usize, a5: usize) callconv(.c) usize {
    if (thread.enter("client.typed")) |on_ui| {
        if (text_len == 0) plugins.composing(on_ui, channel, "") else if (text_len <= longest and mem.readable(text, text_len))
            plugins.composing(on_ui, channel, @as([*]const u8, @ptrFromInt(text))[0..text_len]);
        if (plugins.hides_typing(on_ui, channel)) return 0;
    }
    return typed(client, a1, channel, text, text_len, a5);
}

/// Discord allows 4000 characters, of up to 4 bytes.
const longest = 16_000;

/// `send(out, &client, &message, _)`, on a worker thread. Nobody else has the
/// message yet, so its text can be changed in place.
const Send = struct {
    pub const thread: hook.Thread = .any;

    pub fn enter(c: hook.Context) void {
        mem.forget();
        editFlags(c.arg(2) +% flags_off);
        const string = c.arg(2) +% text_off;
        if (!mem.writable(string, 24)) return text_check.saw(false);
        // A Rust String: capacity, pointer, length.
        const words: *align(1) [3]usize = @ptrFromInt(string);
        const len = words[2];
        // Only an attachment or a sticker: says nothing about the offset.
        if (len == 0) return;
        if (len > 1 << 16 or len > words[0] or !mem.writable(words[1], len)) return text_check.saw(false);
        const text = @as([*]u8, @ptrFromInt(words[1]))[0..len];
        if (!std.unicode.utf8ValidateSlice(text)) return text_check.saw(false);
        text_check.saw(true);
        var buf: [longest]u8 = undefined;
        if (len > buf.len) return;
        @memcpy(buf[0..len], text);
        const new = plugins.edit_message(&buf, len);
        if (new > buf.len or !std.unicode.utf8ValidateSlice(buf[0..new])) return;
        if (new > words[0] and !grow(words, new)) return;
        @memcpy(@as([*]u8, @ptrFromInt(words[1])), buf[0..new]);
        words[2] = new;
    }

    /// The flags a client can set: no embeds, no notification, voice message,
    /// components.
    const settable = 1 << 2 | 1 << 12 | 1 << 13 | 1 << 15;

    fn editFlags(at: usize) void {
        if (flags_off == 0 or flags_check.wrong()) return;
        if (!mem.writable(at, 4)) return flags_check.saw(false);
        const flags: *align(1) u32 = @ptrFromInt(at);
        if (flags.* & ~@as(u32, settable) != 0) return flags_check.saw(false);
        flags_check.saw(true);
        const new = plugins.edit_flags(flags.*) & settable;
        if (new != flags.*) flags.* = new;
    }

    /// A bigger block, from the heap Discord will return it to.
    fn grow(words: *align(1) [3]usize, len: usize) bool {
        if (!os.rust_heap.owns(words[1], words[0])) {
            if (!said.swap(true, .monotonic)) log.info("outgoing: a message's text isn't on the heap we expect, plugins can't make it longer", .{});
            return false;
        }
        const block = os.rust_heap.alloc(len) orelse return false;
        os.rust_heap.free(words[1]);
        words[0] = len;
        words[1] = block;
        return true;
    }
    var said: std.atomic.Value(bool) = .init(false);
};

test "a longer text gets a new block of the same heap" {
    const block = os.rust_heap.alloc(4).?;
    var words: [3]usize = .{ 4, block, 4 };
    try std.testing.expect(Send.grow(&words, 100));
    defer os.rust_heap.free(words[1]);
    try std.testing.expectEqual(100, words[0]);
    try std.testing.expect(os.rust_heap.owns(words[1], 100));
    try std.testing.expect(!os.rust_heap.owns(words[1], 1 << 20));
}
