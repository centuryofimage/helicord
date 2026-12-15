//! Plugins: the ones built into the core (plugins/<id>/plugin.zig, found by
//! build.zig) and DLLs in the plugins folder beside woycord.dll. Both are
//! written against api/woycord.h and get the same `WoyApi` table.
//!
//! What a plugin adds to the UI goes through the watcher, so the Woycord
//! page's toggle for a plugin turns its rules on and off. An element a plugin
//! adds is a template: each place it shows gets an instance of its own, with
//! its own bounds, key and hitbox.
//!
//! Events, options and on/off are kept per plugin here; config.zig saves them.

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
const tooltip = @import("ui/tooltip.zig");
const config = @import("config.zig");
const events = @import("events.zig");
const ui_thread = @import("ui_thread.zig");

pub const Plugin = struct {
    name: []const u8,
    description: []const u8,
    /// Names joined with ", ".
    authors: []const u8 = "",
    /// Its watcher rules: watch.rules()[first..][0..count].
    first: usize,
    count: usize = 0,
    tags: [*c]const [*c]const u8 = null,
    options: [*c]const h.WoyOption = null,
    /// What it exports; null for the core's own features.
    raw: ?*const h.WoyPlugin = null,
    on: bool = true,
    failed: bool = false,

    pub fn optionCount(self: Plugin) usize {
        var n: usize = 0;
        if (self.options != null) while (self.options[n].key != null) : (n += 1) {};
        return n;
    }

    pub fn rules(self: Plugin) []watch.Rule {
        return watch.rules()[self.first..][0..self.count];
    }

    fn apply(self: *Plugin, on: bool) void {
        self.on = on and !self.failed;
        for (self.rules()) |*r| r.enabled = self.on;
    }

    /// Turn it on or off, and remember that. From the Woycord page.
    pub fn set(self: *Plugin, on: bool) void {
        if (self.failed or self.on == on) return;
        self.apply(on);
        config.set(self.name, "enabled", .{ .bool = on });
        const p = self.raw orelse return;
        if (p.toggled) |f| {
            calling = index(self);
            defer calling = null;
            f(&api, @intFromBool(on));
        }
    }

    pub fn int(self: Plugin, o: h.WoyOption) c_int {
        const key = std.mem.span(o.key);
        const v: i64 = switch (o.kind) {
            h.WOY_OPTION_BOOL => @intFromBool(config.getBool(self.name, key) orelse return o.default_value),
            else => config.getInt(self.name, key) orelse return o.default_value,
        };
        return switch (o.kind) {
            h.WOY_OPTION_INT => @intCast(std.math.clamp(v, o.min, o.max)),
            // A choice that a newer version dropped falls back to the default.
            h.WOY_OPTION_SELECT => if (v >= 0 and v < choiceCount(o)) @intCast(v) else o.default_value,
            else => @intCast(v),
        };
    }

    pub fn string(self: Plugin, o: h.WoyOption) []const u8 {
        return config.getString(self.name, std.mem.span(o.key)) orelse if (o.default_string) |d| std.mem.span(d) else "";
    }

    pub fn setOption(self: Plugin, o: h.WoyOption, value: std.json.Value) void {
        config.set(self.name, std.mem.span(o.key), value);
    }
};

pub fn choiceCount(o: h.WoyOption) usize {
    var n: usize = 0;
    if (o.choices != null) while (o.choices[n] != null) : (n += 1) {};
    return n;
}

fn index(p: *const Plugin) usize {
    return (@intFromPtr(p) - @intFromPtr(&list)) / @sizeOf(Plugin);
}

var list: [128]Plugin = undefined;
var count: usize = 0;

pub fn all() []Plugin {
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
    const p = &list[i];
    p.count = watch.rules().len - p.first;
    const default = if (p.raw) |r| r.enabled_by_default != 0 else true;
    p.apply(config.getBool(p.name, "enabled") orelse default);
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
    list[i].raw = p;
    list[i].tags = p.tags;
    list[i].options = p.options;
    calling = i;
    const rc = if (p.start) |f| f(&api) else 0;
    calling = null;
    end(i);
    if (rc != 0) {
        list[i].failed = true;
        list[i].apply(false);
        log.info("plugins: {s} ({s}) failed to start ({d}); turned off", .{ name, from, rc });
        return;
    }
    log.info("plugins: {s} ({s}, {d} rules) is {s}", .{ name, from, list[i].count, if (list[i].on) "on" else "off" });
}

var author_text: [128][96]u8 = undefined;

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
    tooltip.start(&currentTip);
}

// ---- Events --------------------------------------------------------------

fn takesEvents(p: *const Plugin) bool {
    const r = p.raw orelse return false;
    return !p.failed and r.event != null and r.events != null and (p.on or r.events_when_off != 0);
}

fn asksFor(p: *const Plugin, name: []const u8) bool {
    const names = p.raw.?.events;
    var i: usize = 0;
    while (names[i]) |n| : (i += 1) if (std.mem.eql(u8, std.mem.span(n), name)) return true;
    return false;
}

/// On Discord's worker threads: the list is fixed once plugins have started.
pub fn wantsEvent(name: []const u8) bool {
    for (list[0..count]) |*p| if (takesEvents(p) and asksFor(p, name)) return true;
    return false;
}

pub fn editsEvent(name: []const u8) bool {
    for (list[0..count]) |*p| if (p.on and takesEvents(p) and p.raw.?.edit_event != null and asksFor(p, name)) return true;
    return false;
}

/// On Discord's worker threads, so plugins can't call the API from here.
pub fn editEvent(name: []const u8, json: []u8) void {
    for (list[0..count]) |*p| {
        if (!p.on or !takesEvents(p) or !asksFor(p, name)) continue;
        const f = p.raw.?.edit_event orelse continue;
        f(name.ptr, name.len, json.ptr, json.len);
    }
}

pub fn deliverEvent(e: *const events.Event) void {
    if (std.mem.eql(u8, e.name, "READY_SUPPLEMENTAL")) user_settings.forgetOwnId();
    const ev: h.WoyEvent = .{ .name = e.name.ptr, .json = e.json.ptr, .json_len = e.json.len, .sequence = e.sequence };
    for (list[0..count], 0..) |*p, i| {
        if (!takesEvents(p) or !asksFor(p, e.name)) continue;
        calling = i;
        defer calling = null;
        p.raw.?.event.?(&api, &ev);
    }
}

/// Whether a plugin wants to keep quiet that you're typing.
pub fn hidesTyping(channel: u64) bool {
    for (list[0..count], 0..) |*p, i| {
        const r = p.raw orelse continue;
        const f = r.typing orelse continue;
        if (!p.on or p.failed) continue;
        calling = i;
        defer calling = null;
        if (f(&api, channel) != 0) return true;
    }
    return false;
}

/// On a worker thread, like editEvent. Returns the new length.
pub fn editMessage(text: []u8) usize {
    var len = text.len;
    for (list[0..count]) |*p| {
        const r = p.raw orelse continue;
        const f = r.edit_message orelse continue;
        if (p.on and !p.failed and len > 0) len = @min(len, f(text.ptr, len));
    }
    return len;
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
    .element_key = &elementKey,
    .element_size = &elementSize,
    .now_ms = &nowMs,
    .current_user = &currentUser,
    .text_styled = &textStyled,
    .text_width = &textWidth,
    .option_int = &optionInt,
    .option_string = &optionString,
    .set_option_int = &setOptionInt,
    .set_timer = &setTimer,
    .current_guild = &currentGuild,
    .current_channel = &currentChannel,
};

fn elementKey(e: ?*h.WoyElement) callconv(.c) u64 {
    const el: *Instance = @ptrCast(@alignCast(e orelse return 0));
    return el.key;
}

fn elementSize(e: ?*h.WoyElement, w: [*c]f32, hh: [*c]f32) callconv(.c) void {
    const el: *Instance = @ptrCast(@alignCast(e orelse return));
    w.* = el.base.bounds.w;
    hh.* = el.base.bounds.h;
}

fn textStyled(d: ?*h.WoyDraw, x: f32, y: f32, s: [*c]const u8, c: h.WoyColor, size: f32, weight: f32) callconv(.c) void {
    ui_text.face(size, weight).draw(painter(d), x, y, std.mem.span(s), color(c));
}

fn textWidth(s: [*c]const u8, size: f32, weight: f32) callconv(.c) f32 {
    return ui_text.face(size, weight).width(std.mem.span(s));
}

fn findOption(key: [*c]const u8) ?struct { p: *Plugin, o: h.WoyOption } {
    const p = &list[calling orelse return null];
    for (0..p.optionCount()) |i| {
        const o = p.options[i];
        if (std.mem.orderZ(u8, o.key, key) == .eq) return .{ .p = p, .o = o };
    }
    return null;
}

fn optionInt(key: [*c]const u8) callconv(.c) c_int {
    const f = findOption(key) orelse return 0;
    return f.p.int(f.o);
}

fn setOptionInt(key: [*c]const u8, value: c_int) callconv(.c) void {
    const f = findOption(key) orelse return;
    switch (f.o.kind) {
        h.WOY_OPTION_BOOL => f.p.setOption(f.o, .{ .bool = value != 0 }),
        h.WOY_OPTION_INT, h.WOY_OPTION_SELECT => f.p.setOption(f.o, .{ .integer = value }),
        else => {},
    }
}

/// Strings in the settings tree aren't NUL-terminated, so they're handed out
/// as copies, the last few of which stay valid.
var strings: [16][256]u8 = undefined;
var next_string: usize = 0;

fn optionString(key: [*c]const u8) callconv(.c) [*c]const u8 {
    const f = findOption(key) orelse return "";
    const s = f.p.string(f.o);
    const buf = &strings[next_string];
    next_string = (next_string + 1) % strings.len;
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return buf;
}

const TimerFn = *const fn (user: ?*anyopaque, a: [*c]const h.WoyApi) callconv(.c) void;
const Pending = struct { f: ?TimerFn = null, plugin: usize = 0 };
var pending: [64]Pending = @splat(.{});

fn setTimer(ms: u32, f: ?TimerFn, user: ?*anyopaque) callconv(.c) c_int {
    const plugin = calling orelse return -1;
    for (&pending, 0..) |*p, i| {
        if (p.f != null) continue;
        if (!ui_thread.after(ms, i, user, &runTimer)) return -1;
        p.* = .{ .f = f orelse return -1, .plugin = plugin };
        return 0;
    }
    return -1;
}

fn runTimer(i: usize, user: ?*anyopaque) void {
    const p = pending[i];
    pending[i] = .{};
    const f = p.f orelse return;
    if (!list[p.plugin].on) return;
    calling = p.plugin;
    defer calling = null;
    f(user, &api);
}

fn currentUser() callconv(.c) u64 {
    return user_settings.ownId();
}

fn nowMs() callconv(.c) u64 {
    return ui_thread.now();
}

fn currentGuild() callconv(.c) u64 {
    return watch.current_guild;
}

fn currentChannel() callconv(.c) u64 {
    return watch.current_channel;
}

fn apiSvg(d: ?*h.WoyDraw, x: f32, y: f32, w: f32, hh: f32, source: [*c]const u8, c: h.WoyColor) callconv(.c) void {
    painter(d).svg(x, y, w, hh, std.mem.span(source), color(c));
}

fn themeColor(which: h.WoyThemeColor) callconv(.c) h.WoyColor {
    return switch (which) {
        h.WOY_COLOR_ICON => theme.icon,
        h.WOY_COLOR_ICON_HOVER => theme.icon_hover,
        h.WOY_COLOR_DANGER => theme.danger,
        h.WOY_COLOR_HOVER_BG => theme.hover_bg,
        h.WOY_COLOR_TEXT => theme.text,
        h.WOY_COLOR_TEXT_MUTED => theme.text_muted,
        h.WOY_COLOR_ONLINE => theme.online,
        h.WOY_COLOR_IDLE => theme.idle,
        h.WOY_COLOR_DND => theme.dnd,
        h.WOY_COLOR_OFFLINE => theme.offline,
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

/// What a plugin passed to add_element.
const Template = struct {
    desc: h.WoyElementDesc,
    plugin: usize,
    /// Whether where it first showed up is in the log.
    placed: bool = false,
    selector: [128]u8 = undefined,
    steps: [16]watch.Step = undefined,
};

var templates: [64]Template = undefined;
var template_count: usize = 0;

/// One place a template shows in one frame. GPUI keeps the pointer until that
/// frame is painted, and cached views keep its hitbox for longer, so they
/// come from a ring much larger than what one frame can show.
const Instance = struct {
    base: element.Base = .{},
    of: *Template,
    key: u64,
    width: f32,
    height: f32,
    hitbox: u64 = 0,

    pub fn size(self: *Instance) [2]f32 {
        return .{ self.width, self.height };
    }

    pub fn overlay(self: *Instance) bool {
        return self.of.desc.overlay != 0;
    }

    pub fn prepared(self: *Instance, window: *anyopaque) void {
        if (!self.of.placed) {
            self.of.placed = true;
            const at = self.base.bounds;
            log.info("{s}: first shown at {d:.0},{d:.0}, {d:.0}x{d:.0}", .{ list[self.of.plugin].name, at.x, at.y, at.w, at.h });
        }
        // Nothing to click or say: let the cursor move over it without redraws.
        if (self.of.desc.click == null and self.of.desc.tooltip == null) return;
        const b = self.base.bounds;
        self.hitbox = input.insertHitbox(window, .{ b.x, b.y, b.w, b.h });
    }

    pub fn draw(self: *Instance, p: *element.Painter) void {
        const f = self.of.desc.draw orelse return;
        calling = self.of.plugin;
        defer calling = null;
        f(self.of.desc.user, &api, @ptrCast(self), @ptrCast(p));
    }
};

var ring: [4096]Instance = undefined;
var ring_used: usize = 0;
var ring_next: usize = 0;

/// The watcher's question at each match (`Rule.add.keyed`).
fn makeInstance(ctx: usize, key: u64) ?element.AnyElement {
    const t = &templates[ctx];
    var w = t.desc.width;
    var hh = t.desc.height;
    if (t.desc.measure) |f| {
        calling = t.plugin;
        defer calling = null;
        if (f(t.desc.user, &api, key, &w, &hh) == 0) return null;
    }
    const el = &ring[ring_next];
    ring_next = (ring_next + 1) % ring.len;
    ring_used = @max(ring_used, ring_next, @intFromBool(ring_next == 0) * ring.len);
    el.* = .{ .of = t, .key = key, .width = w, .height = hh };
    return element.any(Instance, el);
}

fn addElement(where: [*c]const u8, desc: [*c]const h.WoyElementDesc) callconv(.c) ?*h.WoyElement {
    const plugin = calling orelse return null;
    if (template_count == templates.len or desc == null) return null;
    const t = &templates[template_count];
    t.* = .{ .desc = desc.*, .plugin = plugin };
    const text = std.mem.span(where);
    var sel: watch.Selector = undefined;
    var first = desc.*.prepend != 0;
    if (text.len > 0 and text[0] == '#') {
        // A raw selector, for trying things out.
        if (text.len > t.selector.len) return null;
        @memcpy(t.selector[0..text.len], text);
        sel = watch.Selector.parseRuntime(t.selector[0..text.len], &t.steps) orelse {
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
    _ = watch.add(.{ .selector = sel, .add = .{ .keyed = .{ .ctx = template_count, .make = &makeInstance } }, .prepend = first }) orelse return null;
    template_count += 1;
    return @ptrCast(t);
}

fn apiHovered(e: ?*h.WoyElement) callconv(.c) c_int {
    const el: *Instance = @ptrCast(@alignCast(e orelse return 0));
    return @intFromBool(el.hitbox != 0 and input.hovered(el.hitbox));
}

/// Which element the cursor is on: the template and key, since the instance
/// is a new one every frame.
const Target = struct {
    of: *Template,
    key: u64,

    fn eql(a: ?Target, b: ?Target) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.of == y.of and x.key == y.key;
    }
};

var over: ?Target = null;

var tip: h.WoyTooltip = undefined;
/// A hash of the tooltip last seen by `mouse`: a new one needs a redraw.
var tip_seen: u64 = 0;

/// The tooltip of the element under the cursor (tooltip.zig asks).
fn currentTip(at: [2]f32) ?tooltip.Tip {
    const el = under() orelse return null;
    const f = el.of.desc.tooltip orelse return null;
    const b = el.base.bounds;
    tip.x = at[0] - b.x;
    tip.y = at[1] - b.y;
    tip.about_x = 0;
    tip.about_y = 0;
    tip.about_w = b.w;
    tip.about_h = b.h;
    tip.text[0] = 0;
    calling = el.of.plugin;
    defer calling = null;
    if (f(el.of.desc.user, &api, @ptrCast(el), &tip) == 0) return null;
    const all_text: []const u8 = @ptrCast(&tip.text);
    return .{
        .text = all_text[0 .. std.mem.indexOfScalar(u8, all_text, 0) orelse return null],
        .about = .{ .x = b.x + tip.about_x, .y = b.y + tip.about_y, .w = tip.about_w, .h = tip.about_h },
    };
}
var pressed: ?Target = null;

fn under() ?*Instance {
    const ids = input.hoveredIds();
    if (ids.len == 0) return null;
    for (ring[0..ring_used]) |*el| {
        if (el.hitbox == 0 or !list[el.of.plugin].on) continue;
        if (std.mem.indexOfScalar(u64, ids, el.hitbox) != null) return el;
    }
    return null;
}

fn mouse(kind: input.Kind, at: [2]f32) bool {
    const el = under();
    const now: ?Target = if (el) |e| .{ .of = e.of, .key = e.key } else null;
    var changed = !Target.eql(now, over);
    over = now;
    const seen = if (currentTip(at)) |t| std.hash.Wyhash.hash(@as(u32, @bitCast(t.about.x)), t.text) else 0;
    changed = changed or seen != tip_seen;
    tip_seen = seen;
    switch (kind) {
        .move => {},
        .down => pressed = now,
        .up => {
            if (now != null and Target.eql(now, pressed)) if (now.?.of.desc.click) |f| {
                calling = now.?.of.plugin;
                defer calling = null;
                f(now.?.of.desc.user, &api, @ptrCast(el.?));
                changed = true;
            };
            pressed = null;
        },
    }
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
        try std.testing.expect(b.plugin.name != null and b.plugin.description != null);
        try std.testing.expect(b.plugin.authors != null and b.plugin.authors[0].name != null);
    }
    for (bundled) |b| if (std.mem.eql(u8, b.id, "gameActivityToggle"))
        try std.testing.expectEqualStrings("Nuckyz, RuukuLada, bep", joinAuthors(0, b.plugin.authors));
}
