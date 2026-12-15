//! woycord core, loaded into Phoenix.
//!
//! woycord-launcher loads it into Discord suspended and calls `woycord_init`
//! before Discord's own code runs. Init finds the build file for the running
//! exe (builds.zig) and installs hooks through hook.zig (frida-gum).
//!
//! The element tree mirror (a11y.zig) is still fed from outside: during
//! development a frida script hooks the AccessKit adapter and calls
//! `woy_a11y_on_update`.

const std = @import("std");
const a11y = @import("a11y.zig");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const build_id = @import("build_id");
const watch = @import("watch.zig");
const element = @import("ui/element.zig");
const panel = @import("ui/panel.zig");
const inspect = @import("ui/inspect.zig");
const plugins = @import("plugins.zig");
const user_settings = @import("user_settings.zig");
const settings_page = @import("ui/settings_page.zig");
const input = @import("ui/input.zig");
const slots = @import("slots.zig");

pub const version = "0.0.0";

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

/// Run by woycord-launcher on a thread of its own, after LoadLibrary and before
/// Discord's main thread starts, so it's outside the loader lock and nothing of
/// Discord's is running yet. Returns 0 on success; anything else is logged by
/// the launcher, which then starts Discord anyway.
export fn woycord_init(_: ?*anyopaque) callconv(.winapi) u32 {
    log.open();
    log.info("woycord core starting", .{});
    const b = findBuild() orelse return 2;
    log.info("build {s}", .{b.build.version});

    element.init(b, &at) catch {
        log.info("gpui.style_template: not 0x278 bytes of hex, nothing added", .{});
        return 4;
    };
    hook.init();
    slots.init(b);
    addOwnFeatures();
    panel.client_version = version;
    panel.discord_build = b.build.version;
    settings_page.init(b, &at) catch |err| log.info("settings: page not added ({t})", .{err});
    if (input.start(b, &at)) {
        input.listen(panel.listener);
    } else |err| log.info("input: no mouse input ({t}), the Woycord page won't respond", .{err});
    user_settings.start(b, &at) catch log.info("user settings: could not hook user_settings.state_read", .{});
    plugins.startAll();
    // Last: rules are only added before the watcher runs.
    watch.start(b, &at) catch {
        log.info("watch: could not hook gpui.div_layout_closure, nothing added", .{});
        return 3;
    };
    log.info("watch: started with {d} rules", .{watch.rules().len});
    inspect.start(b, &at) catch log.info("inspect: could not hook gpui.layout_bounds", .{});
    return 0;
}

/// What the core adds by itself, listed on the Woycord page like plugins.
fn addOwnFeatures() void {
    const slot = slots.get("settings_footer") orelse return;
    const footer = slot.selector;
    if (plugins.begin("Version line", "Shows the Woycord version under Discord's in the settings footer.")) |i| {
        _ = watch.add(.{ .selector = footer, .add = .{ .text = "Woycord " ++ version } });
        plugins.end(i);
    }
    if (plugins.begin("Font test", "Draws ProFont samples under the version line.")) |i| {
        _ = watch.add(.{ .selector = footer, .add = .{ .element = element.any(element.Text, &test_small) } });
        _ = watch.add(.{ .selector = footer, .add = .{ .element = element.any(element.Text, &test_large) } });
        plugins.end(i);
    }
}

var test_small: element.Text = .{ .text = "ProFont 12: The quick brown fox, 0123456789" };
var test_large: element.Text = .{ .text = "Woycord", .font = &@import("ui/font.zig").large, .color = .{ .h = 235.0 / 360.0, .s = 0.86, .l = 0.7, .a = 1 } };

extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;

var exe_base: usize = 0;

/// A build-file address in the running exe.
fn at(va: u64) usize {
    return exe_base + @as(usize, @intCast(va - builds.Build.link_base));
}

/// The compiled-in build file whose identity matches the running exe.
fn findBuild() ?*const builds.Build {
    const base: [*]const u8 = @ptrCast(GetModuleHandleW(null) orelse return null);
    exe_base = @intFromPtr(base);
    const id = build_id.fromHeaders(base[0..4096]) orelse {
        log.info("could not read the exe's PE headers", .{});
        return null;
    };
    for (&builds.known) |*b| {
        if (b.build.pe_hash == id.pe_hash and b.build.pe_checksum == id.pe_checksum and b.build.size_of_image == id.size_of_image) return b;
    }
    log.info("no compiled-in build file matches this exe (pe_hash 0x{x}), not hooking anything", .{id.pe_hash});
    return null;
}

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
    _ = builds;
    _ = watch;
    _ = @import("rust.zig");
    _ = @import("ui/font.zig");
    _ = element;
    _ = panel;
    _ = @import("ui/mu.zig");
    _ = @import("slots.zig");
    _ = @import("plugins.zig");
    _ = inspect;
    _ = settings_page;
    _ = input;
}
