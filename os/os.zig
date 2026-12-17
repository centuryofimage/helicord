//! What we ask of the operating system that Zig's standard library doesn't
//! cover. Each system has a file with the same functions; a program imports
//! "os" and doesn't know which one it got.
//!
//! The first part is for any of our programs. The second is for the core, which
//! runs inside Discord: no std.Io there, and paths are UTF-8 with a 0 at the
//! end. Loading the core into Discord is the launcher's own (launcher/<os>.zig).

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

// ---- For the core ----------------------------------------------------------

pub const PathBuffer = [1024]u8;

/// The path of `name` in the folder our library was loaded from.
pub fn beside(buf: *PathBuffer, name: []const u8) ?[:0]const u8 {
    const me = impl.libraryPath(buf) orelse return null;
    const folder = std.mem.lastIndexOfAny(u8, me, "/\\") orelse return null;
    if (folder + 1 + name.len >= buf.len) return null;
    @memcpy(buf[folder + 1 ..][0..name.len], name);
    buf[folder + 1 + name.len] = 0;
    return buf[0 .. folder + 1 + name.len :0];
}

pub const exists = impl.exists;
/// The whole file, or null if it can't be read or is larger than `max`.
pub const readFile = impl.readFile;
/// Write `data` to a new file or over an old one.
pub const writeFile = impl.writeFile;
pub const removeFile = impl.removeFile;
/// Replaces what's at `to`, in one step.
pub const renameFile = impl.renameFile;
pub const makeFolder = impl.makeFolder;
/// Call `f(context, name)` for each file in a folder whose name ends in `suffix`.
pub const eachFile = impl.eachFile;

/// A file that only grows, or the terminal. Each write goes straight out.
pub const Output = impl.Output;
pub const newline = impl.newline;

/// The time of day.
pub const Time = struct { hour: u32, minute: u32, second: u32, ms: u32 };
pub const localTime = impl.localTime;
/// Seconds since 1970, UTC.
pub const unixTime = impl.unixTime;
/// Seconds local time is ahead of UTC at that moment.
pub const localOffset = impl.localOffset;
/// Milliseconds on a clock that only goes forward.
pub const now = impl.now;
/// The same clock or a finer one, in microseconds.
pub const nowMicros = impl.nowMicros;

/// Whether an environment variable is set at all.
pub const hasEnv = impl.hasEnv;
/// Null takes it out.
pub const setEnv = impl.setEnv;

/// A library's file name is "helicord" ++ library_suffix, with "lib" before it
/// where that's the custom.
pub const library_suffix = impl.library_suffix;
pub const Library = impl.Library;
pub const program_suffix = impl.program_suffix;

/// The heap Rust's standard allocator uses, for memory that Discord frees.
/// `owns` says whether a pointer is a block of it with room for that many bytes.
pub const rust_heap = impl.rust_heap;

pub const Region = struct { start: usize, end: usize };
/// Memory around [p, p+len) that can be read, if all of that can.
pub const readableRegion = impl.readableRegion;
/// Whether all of [p, p+len) is plain data that can be written.
pub const writable = impl.writable;
/// Write to a constant of Discord's. Nothing else may be using it.
pub const writeConstant = impl.writeConstant;

/// Where the running exe is mapped. Its first page is its headers.
pub const exeBase = impl.exeBase;

/// Show a file or folder in whatever the user opens those with.
pub const show = impl.show;
/// Open a link in the app registered for its scheme. False if there is none:
/// the system would show an error or a search in a store instead.
/// macOS: LSCopyDefaultApplicationURLForURL, then NSWorkspace openURL.
pub const openUrl = impl.openUrl;

/// The system's own voices, which is also what a browser's speechSynthesis
/// uses. Open, use and close it on one thread: `say` can wait until it's said.
/// macOS: AVSpeechSynthesizer.
pub const Speaker = impl.Speaker;
pub const Speech = struct {
    text: []const u8,
    /// As the system names it; empty or unknown for its default.
    voice: []const u8 = "",
    /// 0 to 1.
    volume: f32 = 1,
    /// 1 is normal, 2 twice as fast.
    rate: f32 = 1,

    /// The speed on a scale that goes from -1, a third of normal, to 1, three
    /// times normal. Chromium maps speechSynthesis's rate like this.
    pub fn speed(s: Speech) f32 {
        return std.math.clamp(@log(@max(s.rate, 0.01)) / @log(3.0), -1, 1);
    }
};

test "speech speed" {
    try std.testing.expectEqual(0, (Speech{ .text = "" }).speed());
    try std.testing.expectApproxEqAbs(1, (Speech{ .text = "", .rate = 3 }).speed(), 0.001);
    try std.testing.expectEqual(-1, (Speech{ .text = "", .rate = 0 }).speed());
}
pub const processId = impl.processId;
/// Start a program that outlives us.
pub const start = impl.start;
/// One that does something for us in the background, without a window.
/// `running` says until when; `close` once it isn't.
pub const Helper = impl.Helper;
pub const exit = impl.exit;

/// Give the calling thread a name, for debuggers and crash dumps. Linux keeps
/// the first 15 bytes.
pub const nameThread = impl.nameThread;
/// Sleep for good.
pub const park = impl.park;

/// Calls on the thread that opened it, from its own event loop. Where that
/// loop can't do it alone (`needs_turns`), through a hook that calls `turn`.
pub const Loop = impl.Loop;

/// Not on Windows: make this library one for LD_PRELOAD. `begin` runs on the
/// main thread before any of Discord's own code.
pub const preload = impl.preload;

test "files" {
    var buf: PathBuffer = undefined;
    const gpa = std.testing.allocator;
    const path = try gpa.dupeSentinel(u8, beside(&buf, "helicord-os-test.txt").?, 0);
    defer gpa.free(path);
    const moved = try gpa.dupeSentinel(u8, beside(&buf, "helicord-os-t\u{e9}st.txt").?, 0);
    defer gpa.free(moved);
    defer removeFile(moved);
    try std.testing.expect(writeFile(path, "some text"));
    try std.testing.expect(writeFile(path, "text"));
    try std.testing.expect(renameFile(path, moved));
    try std.testing.expect(exists(moved) and !exists(path));
    const text = readFile(gpa, moved, 100).?;
    defer gpa.free(text);
    try std.testing.expectEqualStrings("text", text);
    try std.testing.expectEqual(null, readFile(gpa, moved, 3));
    try std.testing.expectEqual(null, readFile(gpa, path, 100));

    const Seen = struct {
        var count: usize = 0;
        fn one(_: void, name: []const u8) void {
            if (std.mem.eql(u8, name, "helicord-os-t\u{e9}st.txt")) count += 1;
        }
    };
    eachFile(beside(&buf, "").?, "st.txt", {}, Seen.one);
    try std.testing.expectEqual(1, Seen.count);

    // A growing file picks up where it was.
    for (0..2) |_| {
        const o = Output.append(moved, 1000).?;
        defer o.close();
        o.write("+");
    }
    const longer = readFile(gpa, moved, 100).?;
    defer gpa.free(longer);
    try std.testing.expectEqualStrings("text++", longer);
    // And starts over when it's too long.
    Output.append(moved, 5).?.close();
    const empty = readFile(gpa, moved, 100).?;
    defer gpa.free(empty);
    try std.testing.expectEqual(0, empty.len);
}

test "memory" {
    var here: u64 = 1;
    const p = @intFromPtr(&here);
    const r = readableRegion(p, 8).?;
    try std.testing.expect(r.start <= p and r.end >= p + 8);
    try std.testing.expect(writable(p, 8));
    const constant = struct {
        const text: [64]u8 align(16) = @splat('a');
    };
    const c = @intFromPtr(&constant.text);
    try std.testing.expect(readableRegion(c, 8) != null and !writable(c, 8));
    try std.testing.expect(writeConstant(c, "b"));
    try std.testing.expectEqual('b', @as(*const volatile u8, @ptrFromInt(c)).*);
    try std.testing.expect(!writable(c, 8));
    try std.testing.expectEqual(null, readableRegion(0x10000, 8));
    try std.testing.expect(!writable(0x10000, 8));
    try std.testing.expect(readableRegion(exeBase(), 4096) != null);
}

test "environment and clocks" {
    try std.testing.expect(!hasEnv("HELICORD_OS_TEST"));
    setEnv("HELICORD_OS_TEST", "1");
    try std.testing.expect(hasEnv("HELICORD_OS_TEST"));
    setEnv("HELICORD_OS_TEST", null);
    try std.testing.expect(!hasEnv("HELICORD_OS_TEST"));
    try std.testing.expect(now() > 0 and nowMicros() > 0 and localTime().hour < 24);
}

test {
    _ = impl;
}
