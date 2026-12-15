//! What Discord is about to tell others, with plugins asked first.

const std = @import("std");
const builds = @import("builds.zig");
const hook = @import("hook.zig");

/// `typed(&client, _, channel, text, text_len, _)`: you typed in a channel.
/// It decides whether the typing request is due and sends it, nothing else,
/// so leaving the call out is all that hiding it takes.
const Typed = fn (client: usize, a1: usize, channel: u64, text: usize, text_len: usize, a5: usize) callconv(.c) usize;

var typed: *const Typed = undefined;
var hides_typing: *const fn (channel: u64) bool = undefined;

pub fn start(b: *const builds.Build, at: *const fn (u64) usize, hides: *const fn (channel: u64) bool) hook.Error!void {
    hides_typing = hides;
    const target = at(b.client.typed.va);
    typed = @ptrFromInt(target);
    typed = @ptrFromInt(try hook.replace(target, @ptrCast(&onTyped)));
}

fn onTyped(client: usize, a1: usize, channel: u64, text: usize, text_len: usize, a5: usize) callconv(.c) usize {
    if (hides_typing(channel)) return 0;
    return typed(client, a1, channel, text, text_len, a5);
}
