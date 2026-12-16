//! What we ask of the operating system that Zig's standard library doesn't
//! cover. Each system has a file with the same functions; a program imports
//! "os" and doesn't know which one it got.
//!
//! Only things any program of ours could use go here. Loading the core into
//! Discord is the launcher's own (launcher/<os>.zig).

const std = @import("std");
const builtin = @import("builtin");

const impl = switch (builtin.os.tag) {
    .windows => @import("windows.zig"),
    .linux => @import("linux.zig"),
    else => @compileError("os/: not ported to this system. Add os/<system>.zig with the functions os.zig passes on"),
};

pub const Message = struct {
    /// The window's title.
    title: []const u8,
    /// The message in one line.
    heading: []const u8,
    text: []const u8,
    /// The button beside OK.
    other: []const u8,
};

pub const Answer = enum { ok, other };

/// Show a native message box with two buttons and wait for an answer. Closing
/// it counts as OK, and so does a system too old to show the other button.
pub fn ask(io: std.Io, gpa: std.mem.Allocator, m: Message) !Answer {
    return impl.ask(io, gpa, m);
}

test {
    _ = impl;
}
