//! Plugins: the ones built into the core (plugins/<id>/plugin.zig, found by
//! build.zig) and DLLs in the plugins folder beside woycord.dll. Both are
//! written against api/woycord.h and get the same `WoyApi` table.
//!
//! What a plugin adds goes through the watcher, so the Woycord page's toggle
//! for a plugin turns its rules on and off. Plugins added to the UI through
//! elements (`add_element`), which get a GPUI hitbox each and their clicks
//! from input.zig.

const std = @import("std");
const h = @import("woycord_h");
const watch = @import("watch.zig");
const element = @import("ui/element.zig");
const input = @import("ui/input.zig");
const ui_text = @import("ui/text.zig");
const log = @import("log.zig");
const user_settings = @import("user_settings.zig");
const slots = @import("slots.zig");
const theme = @import("ui/theme.zig");

pub const Plugin = struct {
    name: []const u8,
    description: []const u8,
    /// Names joined with ", ".
    authors: []const u8 = "",
    /// Its watcher rules: watch.rules()[first..][0..count].
    first: usize,
    count: usize = 0,

    pub fn rules(self: Plugin) []watch.Rule {
        return watch.rules()[self.first..][0..self.count];
    }

    pub fn enabled(self: Plugin) bool {
        for (self.rules()) |r| if (!r.enabled) return false;
        return true;
    }

    pub fn set(self: Plugin, on: bool) void {
        for (self.rules()) |*r| r.enabled = on;
    }
};

var list: [32]Plugin = undefined;
var count: usize = 0;

pub fn all() []const Plugin {
    return list[0..count];
}

/// One of the core's own features, listed like a plugin: its rules are
/// added with watch.add between `begin` and `end`.
pub fn begin(name: []const u8, description: []const u8) ?usize {
    if (count == list.len) return null;
    list[count] = .{ .name = name, .description = description, .first = watch.rules().len };
    count += 1;
    return count - 1;
}

pub fn end(i: usize) void {
    list[i].count = watch.rules().len - list[i].first;
}

/// The plugin whose code is running, for log lines.
var calling: ?usize = null;

fn startPlugin(p: *const h.WoyPlugin, from: []const u8) void {
    const name = std.mem.span(p.name orelse return);
    if (p.api_version != h.WOYCORD_API_VERSION) {
        log.info("plugins: {s} ({s}) is for API {d}, the core has {d}; not loaded", .{ name, from, p.api_version, h.WOYCORD_API_VERSION });
        return;
    }
    const i = begin(name, if (p.description) |d| std.mem.span(d) else "") orelse return;
    list[i].authors = joinAuthors(i, p.authors);
    calling = i;
    const rc = if (p.start) |f| f(&api) else 0;
    calling = null;
    end(i);
    if (rc != 0) {
        list[i].set(false);
        log.info("plugins: {s} ({s}) failed to start ({d}); turned off", .{ name, from, rc });
        return;
    }
    log.info("plugins: started {s} ({s}, {d} rules)", .{ name, from, list[i].count });
}

var author_text: [32][96]u8 = undefined;

fn joinAuthors(i: usize, authors: [*c]const h.WoyAuthor) []const u8 {
    const buf = &author_text[i];
    var w: std.Io.Writer = .fixed(buf);
    if (authors != null) {
        var k: usize = 0;
        while (authors[k].name) |n| : (k += 1) {
            if (k > 0) w.writeAll(", ") catch break;
            w.writeAll(std.mem.span(n)) catch break;
        }
    }
    return w.buffered();
}

/// Start the bundled plugins and the DLLs in the plugins folder.
pub fn startAll() void {
    for (@import("bundled_plugins").list) |b| startPlugin(b.plugin, "built in");
    loadFolder();
    input.listen(.{ .mouse = &mouse });
}

// ---- The API table -------------------------------------------------------

var api: h.WoyApi = .{
    .version = h.WOYCORD_API_VERSION,
    .size = @sizeOf(h.WoyApi),
    .log = &apiLog,
    .add_element = &addElement,
    .hovered = &apiHovered,
    .rect = &apiRect,
    .text = &apiText,
    .get_user_setting = &getUserSetting,
    .set_user_setting = &setUserSetting,
    .redraw = &redraw,
    .theme_color = &themeColor,
    .svg = &apiSvg,
};

fn apiSvg(d: ?*h.WoyDraw, x: f32, y: f32, w: f32, hh: f32, source: [*c]const u8, c: h.WoyColor) callconv(.c) void {
    painter(d).svg(x, y, w, hh, std.mem.span(source), color(c));
}

fn themeColor(which: h.WoyThemeColor) callconv(.c) h.WoyColor {
    return switch (which) {
        h.WOY_COLOR_ICON => theme.icon,
        h.WOY_COLOR_ICON_HOVER => theme.icon_hover,
        h.WOY_COLOR_DANGER => theme.danger,
        h.WOY_COLOR_HOVER_BG => theme.hover_bg,
        else => 0xff00ffff,
    };
}

fn apiLog(message: [*c]const u8) callconv(.c) void {
    const who = if (calling) |i| list[i].name else "plugin";
    log.info("{s}: {s}", .{ who, std.mem.span(message) });
}

fn color(c: h.WoyColor) element.Hsla {
    return @import("ui/mu.zig").hsla(.{ .r = @truncate(c >> 24), .g = @truncate(c >> 16), .b = @truncate(c >> 8), .a = @truncate(c) });
}

fn painter(d: ?*h.WoyDraw) *element.Painter {
    return @ptrCast(@alignCast(d.?));
}

fn apiRect(d: ?*h.WoyDraw, x: f32, y: f32, w: f32, hh: f32, c: h.WoyColor, radius: f32) callconv(.c) void {
    painter(d).rect(x, y, w, hh, color(c), radius);
}

fn apiText(d: ?*h.WoyDraw, x: f32, y: f32, s: [*c]const u8, c: h.WoyColor) callconv(.c) void {
    ui_text.body.draw(painter(d), x, y, std.mem.span(s), color(c));
}

fn getUserSetting(name: [*c]const u8) callconv(.c) c_int {
    const kind = user_settings.kindOf(std.mem.span(name)) orelse return -1;
    const v = user_settings.get(kind) orelse return -1;
    return @intFromBool(v);
}

fn setUserSetting(name: [*c]const u8, value: c_int) callconv(.c) c_int {
    const kind = user_settings.kindOf(std.mem.span(name)) orelse return -1;
    return if (user_settings.set(kind, value != 0)) 0 else -1;
}

fn redraw() callconv(.c) void {
    input.redraw();
}

// ---- Elements ------------------------------------------------------------

const PluginElement = struct {
    base: element.Base = .{},
    desc: h.WoyElementDesc,
    plugin: usize,
    rule: *watch.Rule = undefined,
    selector: [128]u8 = undefined,
    steps: [16]watch.Step = undefined,
    hitbox: ?u64 = null,
    hover: bool = false,

    pub fn size(self: *PluginElement) [2]f32 {
        return .{ self.desc.width, self.desc.height };
    }

    pub fn prepared(self: *PluginElement, window: *anyopaque) void {
        const b = self.base.bounds;
        self.hitbox = input.insertHitbox(window, .{ b.x, b.y, b.w, b.h });
    }

    pub fn draw(self: *PluginElement, p: *element.Painter) void {
        const f = self.desc.draw orelse return;
        calling = self.plugin;
        defer calling = null;
        f(self.desc.user, &api, @ptrCast(self), @ptrCast(p));
    }

    fn live(self: *PluginElement) bool {
        return self.rule.enabled and if (self.hitbox) |id| input.hovered(id) else false;
    }
};

var elements: [32]PluginElement = undefined;
var element_count: usize = 0;

fn addElement(where: [*c]const u8, desc: [*c]const h.WoyElementDesc) callconv(.c) ?*h.WoyElement {
    const plugin = calling orelse return null;
    if (element_count == elements.len or desc == null) return null;
    const el = &elements[element_count];
    el.* = .{ .desc = desc.*, .plugin = plugin };
    const text = std.mem.span(where);
    var sel: watch.Selector = undefined;
    var first = desc.*.prepend != 0;
    if (text.len > 0 and text[0] == '#') {
        // A raw selector, for trying things out.
        if (text.len > el.selector.len) return null;
        @memcpy(el.selector[0..text.len], text);
        sel = watch.Selector.parseRuntime(el.selector[0..text.len], &el.steps) orelse {
            log.info("plugins: {s}: bad selector \"{s}\"", .{ list[plugin].name, text });
            return null;
        };
    } else {
        const slot = slots.get(text) orelse {
            log.info("plugins: {s}: no slot \"{s}\" on this build", .{ list[plugin].name, text });
            return null;
        };
        sel = slot.selector;
        first = slot.first;
    }
    el.rule = watch.add(.{ .selector = sel, .add = .{ .element = element.any(PluginElement, el) }, .prepend = first }) orelse return null;
    element_count += 1;
    return @ptrCast(el);
}

fn apiHovered(e: ?*h.WoyElement) callconv(.c) c_int {
    const el: *PluginElement = @ptrCast(@alignCast(e orelse return 0));
    return @intFromBool(el.hover);
}

/// The element the left button went down on.
var pressed: ?*PluginElement = null;

fn mouse(kind: input.Kind, _: [2]f32) bool {
    var changed = false;
    for (elements[0..element_count]) |*el| {
        const over = el.live();
        if (over != el.hover) {
            el.hover = over;
            changed = true;
        }
        switch (kind) {
            .move => {},
            .down => if (over) {
                pressed = el;
            },
            .up => if (over and pressed == el) {
                if (el.desc.click) |f| {
                    calling = el.plugin;
                    f(el.desc.user, &api, @ptrCast(el));
                    calling = null;
                }
                changed = true;
            },
        }
    }
    if (kind == .up) pressed = null;
    return changed;
}

// ---- DLLs in the plugins folder -------------------------------------------

const WCHAR = u16;
const BOOL = std.os.windows.BOOL;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

extern "kernel32" fn GetModuleHandleExW(flags: u32, address: ?*const anyopaque, module: *?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]WCHAR, size: u32) callconv(.winapi) u32;
extern "kernel32" fn FindFirstFileW(pattern: [*:0]const WCHAR, data: *FindData) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FindNextFileW(handle: *anyopaque, data: *FindData) callconv(.winapi) BOOL;
extern "kernel32" fn FindClose(handle: *anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn LoadLibraryW(name: [*:0]const WCHAR) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

const FindData = extern struct {
    attributes: u32,
    times: [6]u32,
    size_high: u32,
    size_low: u32,
    reserved: [2]u32,
    name: [260]WCHAR,
    alt_name: [14]WCHAR,
    // Older SDKs stop here; newer ones add three fields we don't read.
    extra: [3]u32,
};
const invalid_handle: usize = std.math.maxInt(usize);

fn loadFolder() void {
    var me: ?*anyopaque = null;
    if (GetModuleHandleExW(0x4 | 0x2, @ptrCast(&loadFolder), &me) == .FALSE) return;
    var path: [600]WCHAR = undefined;
    const n = GetModuleFileNameW(me, &path, 480);
    if (n == 0 or n >= 480) return;
    const dir_end = (std.mem.lastIndexOfScalar(WCHAR, path[0..n], '\\') orelse return) + 1;
    const sub = L("plugins\\");
    @memcpy(path[dir_end..][0..sub.len], sub);
    const base = dir_end + sub.len;
    const pattern = L("*.dll");
    @memcpy(path[base..][0..pattern.len], pattern);
    path[base + pattern.len] = 0;

    var data: FindData = undefined;
    const find = FindFirstFileW(@ptrCast(&path), &data) orelse return;
    if (@intFromPtr(find) == invalid_handle) return;
    defer _ = FindClose(find);
    while (true) {
        const name = std.mem.sliceTo(&data.name, 0);
        if (base + name.len + 1 < path.len) {
            @memcpy(path[base..][0..name.len], name);
            path[base + name.len] = 0;
            loadDll(@ptrCast(&path), name);
        }
        if (FindNextFileW(find, &data) == .FALSE) break;
    }
}

fn loadDll(path: [*:0]const WCHAR, name: []const WCHAR) void {
    var utf8: [260]u8 = undefined;
    const len = std.unicode.utf16LeToUtf8(&utf8, name) catch 0;
    const shown = utf8[0..len];
    const module = LoadLibraryW(path) orelse {
        log.info("plugins: could not load {s}", .{shown});
        return;
    };
    const entry: *const fn () callconv(.c) [*c]const h.WoyPlugin = @ptrCast(GetProcAddress(module, "woycord_plugin") orelse {
        log.info("plugins: {s} has no woycord_plugin export", .{shown});
        return;
    });
    const p = entry() orelse return;
    startPlugin(p, shown);
}

test "bundled plugins carry their metadata" {
    const bundled = @import("bundled_plugins").list;
    try std.testing.expect(bundled.len > 0);
    for (bundled) |b| {
        try std.testing.expectEqual(@as(u32, h.WOYCORD_API_VERSION), b.plugin.api_version);
        try std.testing.expect(b.plugin.name != null and b.plugin.start != null);
        try std.testing.expect(b.plugin.authors != null and b.plugin.authors[0].name != null);
    }
    try std.testing.expectEqualStrings("Nuckyz, RuukuLada, bep", joinAuthors(0, bundled[0].plugin.authors));
}
