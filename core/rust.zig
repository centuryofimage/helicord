//! Rust types as Discord's build lays them out, for passing values into
//! Phoenix and reading them back.
//!
//! Rust doesn't promise any of these layouts. They are what rustc
//! 739adecd (nightly-2026-11-25) does for Discord's build, checked on
//! x86_64 Windows (lab/layout.sh, and live). What can differ per platform:
//! - Field order is chosen by the compiler from sizes and alignments, which
//!   are the same on every 64-bit target we care about, so these should
//!   hold on x86_64 and arm64, Windows, macOS and Linux. Check each one on
//!   a new target with the lab before trusting it.
//! - Calling conventions do differ. Rust's own ABI follows the platform's C
//!   convention for pointers and integers, which `callconv(.c)` matches; two
//!   word results (a fat pointer) come back in rax:rdx on x86_64 and x0:x1
//!   on arm64. Aggregates bigger than two words are passed by pointer.

const std = @import("std");

/// `String` and `Vec<u8>`: capacity, pointer, length. Text builders take one
/// by value and drop it after copying, which frees `ptr` unless `cap` is 0.
pub const String = extern struct {
    cap: usize = 0,
    ptr: [*]const u8,
    len: usize,

    /// A String that borrows `s`: capacity 0, so dropping it frees nothing.
    pub fn borrowed(s: []const u8) String {
        return .{ .ptr = s.ptr, .len = s.len };
    }
};

/// `core::panic::Location`, which `#[track_caller]` functions take as a hidden
/// last argument. They only keep it for panic messages and debugging.
pub const Location = extern struct {
    file: [*]const u8,
    file_len: usize,
    line: u32 = 1,
    column: u32 = 1,
};

/// Ours, for every such call. They want a `&'static`, so it's a global.
pub const location: Location = .{ .file = "helicord", .file_len = "helicord".len };

/// GPUI's `SharedString` (a SmolStr). Byte 0 is the kind: 0..=23 inline text
/// of that length (from byte 1), 24 a `&'static str` at +8, 25 an `Arc<str>`
/// at +8 whose text starts 16 bytes in (after the two counts). 0xff is
/// `Option<SharedString>::None`.
pub const SharedString = extern struct {
    tag: u8,
    inline_rest: [7]u8 = @splat(0),
    ptr: usize = 0,
    len: usize = 0,

    pub const static_tag = 24;
    pub const arc_tag = 25;
    pub const none_tag = 0xff;

    pub fn static(s: []const u8) SharedString {
        return .{ .tag = static_tag, .ptr = @intFromPtr(s.ptr), .len = s.len };
    }

    /// The text, if this is one of the three kinds. Doesn't check that the
    /// memory is readable: see mem.zig for values that may be garbage.
    pub fn text(self: *const SharedString) ?[]const u8 {
        return switch (self.tag) {
            0...23 => @as([*]const u8, @ptrCast(self))[1 .. 1 + self.tag],
            static_tag => @as([*]const u8, @ptrFromInt(self.ptr))[0..self.len],
            arc_tag => @as([*]const u8, @ptrFromInt(self.ptr + 16))[0..self.len],
            else => null,
        };
    }
};

/// The first three entries of every trait-object vtable. Methods follow in
/// the order the trait declares them.
pub const VtableHeader = extern struct {
    drop_in_place: ?*const fn (*anyopaque) callconv(.c) void,
    size: usize,
    alignment: usize,
};

/// `&dyn Trait` / `&mut dyn Trait`: data, then vtable.
pub fn Dyn(comptime Vtable: type) type {
    return extern struct {
        data: *anyopaque,
        vtable: *const Vtable,
    };
}

/// What an `Rc<T>` points at.
pub fn RcBox(comptime T: type) type {
    return extern struct {
        strong: usize,
        weak: usize,
        value: T,
    };
}

/// An `Rc` that Rust can clone and drop as often as it likes without ever
/// freeing it: the strong count starts far above anything it can reach.
/// For values that live in our memory for the life of the process. Keep it
/// in a `var`: clones and drops write the counts, and a `const` is read-only.
pub fn immortalRc(comptime T: type, value: T) RcBox(T) {
    return .{ .strong = 1 << 48, .weak = 1, .value = value };
}

test "SharedString text" {
    var inl: SharedString = .{ .tag = 3 };
    const b: [*]u8 = @ptrCast(&inl);
    b[1] = 'a';
    b[2] = 'b';
    b[3] = 'c';
    try std.testing.expectEqualStrings("abc", inl.text().?);
    const st = SharedString.static("hello");
    try std.testing.expectEqualStrings("hello", st.text().?);
    try std.testing.expectEqual(@as(?[]const u8, null), (SharedString{ .tag = 0xff }).text());
}
