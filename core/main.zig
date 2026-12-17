//! helicord core, loaded into Phoenix.
//!
//! helicord-launcher loads it, and it starts before Discord's own code runs:
//! Windows calls `helicord_init`, Linux a constructor. It finds the build file for the running
//! exe (builds.zig) and installs hooks through hook.zig (frida-gum).
//!
//! The element tree mirror (a11y.zig) is still fed from outside: during
//! development a frida script hooks the AccessKit adapter and calls
//! `heli_a11y_on_update`.

const std = @import("std");
const builtin = @import("builtin");
const os = @import("os");
const a11y = @import("a11y.zig");
const builds = @import("builds.zig");
const hook = @import("hook.zig");
const log = @import("log.zig");
const build_id = @import("build_id");
const full_tree = @import("full_tree.zig");
const watch = @import("watch.zig");
const element = @import("ui/element.zig");
const text = @import("ui/text.zig");
const font = @import("ui/font.zig");
const theme = @import("ui/theme.zig");
const panel = @import("ui/panel.zig");
const pages = @import("ui/pages.zig");
const inspect = @import("ui/inspect.zig");
const views = @import("ui/views.zig");
const embeds = @import("embeds.zig");
const plugins = @import("plugins.zig");
const user_settings = @import("user_settings.zig");
const settings_page = @import("ui/settings_page.zig");
const input = @import("ui/input.zig");
const notice = @import("ui/notice.zig");
const slots = @import("slots.zig");
const links = @import("links.zig");
const outgoing = @import("outgoing.zig");
const blocks = @import("blocks.zig");
const sounds = @import("sounds.zig");
const events = @import("events.zig");
const reload = @import("reload.zig");
const ui_thread = @import("ui_thread.zig");
const thread = @import("thread.zig");

pub const version = @import("version").string;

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

comptime {
    if (builtin.os.tag != .windows and !builtin.is_test) os.preload(initOnMainThread);
}

/// Linux: on Discord's main thread before its own code, with LD_PRELOAD. GPUI
/// runs its UI there.
fn initOnMainThread() void {
    log.open();
    log.info("helicord core starting", .{});
    startSign();
    const on_ui = thread.starting();
    if (start(on_ui) != 0) return;
    ui_thread.ensure(on_ui);
    inspect.listen(on_ui);
}

/// Windows: run by helicord-launcher on a thread of its own, after LoadLibrary
/// and before Discord's main thread starts, so it's outside the loader lock and
/// nothing of Discord's is running yet. Returns 0 on success; anything else is
/// logged by the launcher, which then starts Discord anyway.
export fn helicord_init(_: ?*anyopaque) callconv(.c) u32 {
    log.open();
    log.info("helicord core starting", .{});
    startSign();
    defer thread.started();
    return start(thread.starting());
}

/// A thread that does nothing but have a name. Discord's crash reports list the
/// threads, so whoever reads one sees that the client was modded. Not after a
/// reload: the first core is never unloaded, so its thread is still there.
fn startSign() void {
    const Sign = struct {
        fn run() void {
            os.nameThread("helicord-discord-devs-pls-ignore");
            os.park();
        }
    };
    // Not smaller: on Linux, Discord's thread-local data has to fit in it too.
    const t = std.Thread.spawn(.{ .stack_size = 1 << 20 }, Sign.run, .{}) catch |err| {
        log.info("sign thread: not started ({t})", .{err});
        return;
    };
    t.detach();
}

/// Called by the core this one replaces, on the UI thread between frames
/// (reload.zig). Its hooks are already out.
export fn helicord_reload(from: *const reload.Handover) callconv(.c) u32 {
    log.open();
    log.info("helicord core reloading", .{});
    if (from.version != reload.version_now) return 5;
    const on_ui = thread.enter("helicord_reload") orelse return 6;
    user_settings.adopt(on_ui, from.client);
    const rc = start(on_ui);
    if (rc != 0) return rc;
    // Plugins set timers when they get events, and timers need our window.
    ui_thread.ensure(on_ui);
    inspect.listen(on_ui);
    if (from.events) |list| events.replay(on_ui, list[0..from.event_count]);
    log.info("reload: done, {d} events replayed", .{from.event_count});
    // Every view again, so nothing of the old core's is left on screen.
    input.adopt(on_ui, from.window);
    if (from.window != 0) input.refreshNow(on_ui);
    return 0;
}

fn start(on_ui: thread.Ui) u32 {
    const b = findBuild() orelse return 2;
    log.info("build {s}", .{b.build.version});
    @import("config.zig").load();
    const ui = has(b, "gpui", "no UI of ours") and has(b, "slots", "no UI of ours");

    if (ui) element.init(b, &at) catch {
        log.info("gpui.style_template: not 0x278 bytes of hex, nothing added", .{});
        return 4;
    };
    hook.init();
    if (ui) {
        slots.init(b);
        text.init(b, &at);
        full_tree.init(b);
        views.init(b, &at);
        addOwnFeatures(on_ui);
        pages.client_version = version;
        pages.discord_build = b.build.version;
        if (has(b, "settings", "no Helicord page")) settings_page.init(b, &at) catch |err| log.info("settings: page not added ({t})", .{err});
        if (input.start(b, &at)) {
            input.listen(panel.listener);
        } else |err| log.info("input: no mouse input ({t}), the Helicord page won't respond", .{err});
    }
    if (os.Loop.needs_turns and has(b, "loop", "plugins get no events or timers"))
        hook.attach(at(b.loop.dispatch.va), ui_thread.Turn) catch log.info("ui thread: could not hook loop.dispatch", .{});
    if (has(b, "user_settings", "plugins can't read Discord's settings"))
        user_settings.start(b, &at) catch log.info("user settings: could not hook user_settings.state_read", .{});
    if (has(b, "embeds", "plugins can't change embedded players")) embeds.start(on_ui, b, &at);
    plugins.startAll(on_ui);
    if (ui) notice.start(on_ui);
    if (b.events.dispatch_apply.known()) events.start(b, &at, &plugins.wantsEvent, &plugins.editsEvent, &plugins.editEvent, &plugins.deliverEvent) catch log.info("events: could not hook events.dispatch_apply, plugins get no gateway events", .{});
    outgoing.start(b, &at, .{ .hides_typing = &plugins.hidesTyping, .composing = &plugins.composing, .edit_message = &plugins.editMessage, .edit_flags = &plugins.editFlags, .edit_command = &plugins.editCommand });
    sounds.start(b, &at, &plugins.sound);
    links.start(b, &at, .{ .trusts = &plugins.trustsLink, .opens = &plugins.opensLink });
    blocks.start(b, &at, &plugins.blocks);
    if (!ui) return 0;
    // Last: rules are only added before the watcher runs.
    watch.start(b, &at) catch {
        log.info("watch: could not hook gpui.div_layout_closure, nothing added", .{});
        return 3;
    };
    log.info("watch: started with {d} rules", .{watch.rules().len});
    inspect.start(b, &at) catch log.info("inspect: could not hook gpui.layout_bounds", .{});
    return 0;
}

/// Whether this build has every entry of a table. Only a partial build file
/// (builds.zig) lacks any.
fn has(b: *const builds.Build, comptime table: []const u8, without: []const u8) bool {
    const entry = b.missing(table) orelse return true;
    log.info("{s} unknown on this build, so {s}", .{ entry, without });
    return false;
}

/// Like the version lines above it.
const version_face: text.Face = .{ .size = 10.5, .weight = 400, .line_height = 16, .fallback = &font.small };
var version_line: element.Text = .{ .text = "Helicord " ++ version, .face = &version_face, .color = theme.hsla(0x94959cff) };

/// What the core adds by itself, listed on the Helicord page like plugins.
fn addOwnFeatures(on_ui: thread.Ui) void {
    const slot = slots.get("settings_footer") orelse return;
    const footer = slot.selector;
    if (plugins.begin("Version line", "Shows the Helicord version under Discord's in the settings footer.")) |i| {
        _ = watch.add(on_ui, .{ .selector = footer, .add = .{ .element = element.any(element.Text, &version_line) } });
        plugins.end(on_ui, i);
    }
}

var exe_base: usize = 0;

/// A build-file address in the running exe.
fn at(va: u64) usize {
    return exe_base + @as(usize, @intCast(va - builds.Build.link_base));
}

/// The compiled-in build file whose identity matches the running exe.
fn findBuild() ?*const builds.Build {
    exe_base = os.exeBase();
    const headers: [*]const u8 = @ptrFromInt(exe_base);
    const id = build_id.fromHeaders(headers[0..4096]) orelse {
        log.info("could not read the exe's headers", .{});
        return null;
    };
    for (&builds.known) |*k| if (k.id.eql(id)) return &k.build;
    log.info("no compiled-in build file matches this exe ({f}), not hooking anything", .{id});
    return null;
}

/// Called with each `accesskit::TreeUpdate` Phoenix sends to its Windows
/// adapter (build 2.0.101321: third argument of 0x14d3cd6c0).
export fn heli_a11y_on_update(update: *const a11y.TreeUpdate) void {
    lock.acquire();
    defer lock.release();
    tree.apply(gpa, update) catch return;
    // Pruning walks the whole tree, so do it now and then, not every frame.
    if (tree.updates % 64 == 0) tree.prune(gpa) catch {};
}

/// Write the current tree as indented text into `buf`. Returns the number of
/// bytes written; output is cut off when `buf` is full.
export fn heli_a11y_dump(buf: [*]u8, cap: usize) usize {
    lock.acquire();
    defer lock.release();
    tree.prune(gpa) catch {};
    var w: std.Io.Writer = .fixed(buf[0..cap]);
    tree.dump(&w) catch {};
    return w.end;
}

/// Number of TreeUpdates seen and elements currently held.
export fn heli_a11y_stats(updates: *u64, elements: *u64) void {
    lock.acquire();
    defer lock.release();
    updates.* = tree.updates;
    elements.* = tree.elements.count();
}

test {
    _ = a11y;
    _ = builds;
    _ = @import("offsets.zig");
    _ = thread;
    _ = watch;
    _ = full_tree;
    _ = embeds;
    _ = views;
    _ = @import("rust.zig");
    _ = @import("ui/font.zig");
    _ = @import("ui/text.zig");
    _ = element;
    _ = panel;
    _ = pages;
    _ = @import("ui/widgets.zig");
    _ = @import("ui/tooltip.zig");
    _ = @import("ui/mu.zig");
    _ = @import("slots.zig");
    _ = @import("plugins.zig");
    _ = @import("config.zig");
    _ = events;
    _ = inspect;
    _ = settings_page;
    _ = input;
}
