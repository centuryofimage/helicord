//! Discord leaves out of its elements what only a screen reader would use,
//! until something asks for the accessibility tree: the names of messages and
//! channels (author_id), and some Divs in between. Our selectors need both, so
//! we turn on the flag that asking turns on.
//!
//! GPUI's `Window` shares that flag (`a11y.active_flag`, an Arc<AtomicBool>)
//! with the system's accessibility adapter. Setting it doesn't start the
//! adapter: GPUI builds the tree each frame, and the adapter drops it.

const std = @import("std");
const builds = @import("builds.zig");
const input = @import("ui/input.zig");
const mem = @import("mem.zig");
const offsets = @import("offsets.zig");
const text = @import("ui/text.zig");
const thread = @import("thread.zig");
const ui_thread = @import("ui_thread.zig");

const Ui = thread.Ui;

var flag_field: usize = 0;
var check: offsets.Check = .{ .entry = "gpui.accessibility_flag", .without = "most of what plugins add shows only with a screen reader on" };
var scheduled = false;

/// The flag of the window last seen. We hold a count on it, so it can be read
/// without asking whether it's still there. It stays set until the adapter
/// clears it (a screen reader quit).
var known: ?*Inner = null;

pub fn init(b: *const builds.Build) void {
    flag_field = @intCast(b.gpui.accessibility_flag.value);
}

/// Called as GPUI lays out `window`, for each list row and view too, so this
/// is two loads once the flag is on. It may only change between frames: GPUI
/// expects the same answer all through one.
pub fn want(on_ui: Ui, window: usize) void {
    if (scheduled or check.wrong()) return;
    if (known) |k| if (@as(*const usize, @ptrFromInt(window + flag_field)).* == @intFromPtr(k) and isOn(k)) return;
    const flag = find(window);
    check.saw(flag != null);
    if (isOn(flag orelse return)) return keep(flag.?);
    scheduled = ui_thread.after(on_ui, 1, window, null, turnOn);
}

fn turnOn(on_ui: Ui, window: usize, _: ?*anyopaque) void {
    scheduled = false;
    // It may have closed since.
    if (!text.isWindow(window)) return;
    const flag = find(window) orelse return;
    @atomicStore(u8, &flag.flag, 1, .seq_cst);
    keep(flag);
    // What's on screen was built without it.
    input.refresh(on_ui, window);
}

fn isOn(flag: *const Inner) bool {
    return @atomicLoad(u8, &flag.flag, .monotonic) != 0;
}

fn keep(flag: *Inner) void {
    if (known == flag) return;
    _ = @atomicRmw(usize, &flag.strong, .Add, 1, .monotonic);
    // Never freed if ours is the last count, which is 24 bytes a window.
    if (known) |k| _ = @atomicRmw(usize, &k.strong, .Sub, 1, .release);
    known = flag;
}

fn find(window: usize) ?*Inner {
    const arc = mem.read(usize, window +% flag_field) orelse return null;
    const inner = mem.read(Inner, arc) orelse return null;
    // The window and the adapter each hold a count, and cores before this one.
    if (inner.strong == 0 or inner.strong > 1 << 16 or inner.weak == 0 or inner.weak > 1 << 16 or inner.flag > 1) return null;
    return @ptrFromInt(arc);
}

/// ArcInner<AtomicBool>.
const Inner = extern struct { strong: usize, weak: usize, flag: u8 };

test "only something that looks like the flag" {
    var inner: Inner = .{ .strong = 3, .weak = 1, .flag = 0 };
    var window: [2]usize = .{ 0, @intFromPtr(&inner) };
    flag_field = 8;
    defer flag_field = 0;
    try std.testing.expect(find(@intFromPtr(&window)) != null);
    inner.flag = 7;
    try std.testing.expect(find(@intFromPtr(&window)) == null);
    inner = .{ .strong = std.math.maxInt(usize), .weak = 1, .flag = 0 };
    try std.testing.expect(find(@intFromPtr(&window)) == null);
    inner = .{ .strong = 3, .weak = 1, .flag = 1 };
    keep(find(@intFromPtr(&window)).?);
    keep(find(@intFromPtr(&window)).?);
    defer known = null;
    try std.testing.expectEqual(4, inner.strong);
    window[1] = 5;
    try std.testing.expect(find(@intFromPtr(&window)) == null);
}
