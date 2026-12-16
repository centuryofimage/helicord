//! What Discord is about to tell others, with plugins asked first.

const std = @import("std");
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
    /// Returns the new length, at most the old one. On a worker thread.
    edit_message: *const fn (text: []u8) usize,
};

var typed: *const Typed = undefined;
var plugins: Plugins = undefined;
var text_off: usize = 0;
var text_check: offsets.Check = .{ .entry = "client.message_text", .without = "plugins can't change messages", .misses = 3 };

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, p: Plugins) void {
    plugins = p;
    text_off = b.client.message_text.value;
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
    if (thread.enter("client.typed")) |on_ui| if (plugins.hides_typing(on_ui, channel)) return 0;
    return typed(client, a1, channel, text, text_len, a5);
}

/// `send(out, &client, &message, _)`, on a worker thread. Nobody else has the
/// message yet, so its text can be changed in place.
const Send = struct {
    pub const thread: hook.Thread = .any;

    pub fn enter(c: hook.Context) void {
        mem.forget();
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
        words[2] = @min(plugins.edit_message(text), len);
    }
};
