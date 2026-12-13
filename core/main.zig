//! woycord core, loaded into Phoenix.
//!
//! For now it only keeps the element tree (a11y.zig). Hooks are installed from
//! outside: during development a frida script hooks the AccessKit adapter and
//! calls `woy_a11y_on_update`. The core will install its own hooks later,
//! behind `hook.zig` (docs/design.md, "The hook backend").

const std = @import("std");
const a11y = @import("a11y.zig");

const gpa = std.heap.smp_allocator;

var tree: a11y.Tree = .{};
var lock: SpinLock = .{};

/// The render thread holds this for one TreeUpdate; readers for one dump.
/// Short critical sections and no Io instance in a DLL, so a spinlock.
const SpinLock = struct {
    held: std.atomic.Value(bool) = .init(false),

    fn acquire(l: *SpinLock) void {
        while (l.held.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }

    fn release(l: *SpinLock) void {
        l.held.store(false, .release);
    }
};

/// Called with each `accesskit::TreeUpdate` Phoenix sends to its Windows
/// adapter (build 2.0.101321: third argument of 0x14d3cd6c0).
export fn woy_a11y_on_update(update: *const a11y.TreeUpdate) void {
    lock.acquire();
    defer lock.release();
    tree.apply(gpa, update) catch return;
    // Pruning walks the whole tree, so do it now and then, not every frame.
    if (tree.updates % 64 == 0) tree.prune(gpa) catch {};
}

/// Write the current tree as indented text into `buf`. Returns the number of
/// bytes written; output is cut off when `buf` is full.
export fn woy_a11y_dump(buf: [*]u8, cap: usize) usize {
    lock.acquire();
    defer lock.release();
    tree.prune(gpa) catch {};
    var w: std.Io.Writer = .fixed(buf[0..cap]);
    tree.dump(&w) catch {};
    return w.end;
}

/// Number of TreeUpdates seen and elements currently held.
export fn woy_a11y_stats(updates: *u64, elements: *u64) void {
    lock.acquire();
    defer lock.release();
    updates.* = tree.updates;
    elements.* = tree.elements.count();
}

test {
    _ = a11y;
}
