//! Plugins: the ones built into the core (plugins/<id>/plugin.zig, found by
//! build.zig) and DLLs in the plugins folder beside helicord.dll. Both are
//! written against api/helicord.h and get the same `HeliApi` table.
//!
//! What a plugin adds to the UI goes through the watcher, so the Helicord
//! page's toggle for a plugin turns its rules on and off. An element a plugin
//! adds is a template: each place it shows gets an instance of its own, with
//! its own bounds, key and hitbox.
//!
//! Events, options and on/off are kept per plugin here; config.zig saves them.

const std = @import("std");
const os = @import("os");
const h = @import("helicord_h");
const watch = @import("watch.zig");
const element = @import("ui/element.zig");
const input = @import("ui/input.zig");
const ui_text = @import("ui/text.zig");
const log = @import("log.zig");
const user_settings = @import("user_settings.zig");
const slots = @import("slots.zig");
const theme = @import("ui/theme.zig");
const tooltip = @import("ui/tooltip.zig");
const views = @import("ui/views.zig");
const config = @import("config.zig");
const events = @import("events.zig");
const embeds = @import("embeds.zig");
const speech = @import("speech.zig");
const menus = @import("menus.zig");
const ui_thread = @import("ui_thread.zig");
const thread = @import("thread.zig");
const Ui = thread.Ui;

pub const Plugin = struct {
    name: []const u8,
    description: []const u8,
    /// Names joined with ", ".
    authors: []const u8 = "",
    /// Its watcher rules: watch.rules()[first..][0..count].
    first: usize,
    count: usize = 0,
    tags: [*c]const [*c]const u8 = null,
    options: [*c]const h.HeliOption = null,
    /// What it exports; null for the core's own features.
    raw: ?*const h.HeliPlugin = null,
    on: bool = true,
    /// Where its elements go, for `redraw`.
    seen: views.Seen = .{},
    failed: bool = false,

    pub fn optionCount(self: Plugin) usize {
        var n: usize = 0;
        if (self.options != null) while (self.options[n].key != null) : (n += 1) {};
        return n;
    }

    pub fn rules(self: Plugin) []watch.Rule {
        return watch.rules()[self.first..][0..self.count];
    }

    /// For worker threads, where the page may be changing it.
    fn isOn(self: *const Plugin) bool {
        return @atomicLoad(bool, &self.on, .monotonic);
    }

    fn apply(self: *Plugin, on: bool) void {
        @atomicStore(bool, &self.on, on and !self.failed, .monotonic);
        for (self.rules()) |*r| r.enabled = self.on;
    }

    /// Turn it on or off, and remember that. From the Helicord page.
    pub fn set(self: *Plugin, on_ui: Ui, on: bool) void {
        if (self.failed or self.on == on) return;
        self.apply(on);
        config.set(on_ui, self.name, "enabled", .{ .bool = on });
        defer updateEmbeds(on_ui);
        const p = self.raw orelse return;
        if (on) self.optionsChanged();
        if (p.toggled) |f| {
            calling = index(self);
            defer calling = null;
            f(&api, @intFromBool(on));
        }
    }

    pub fn int(self: Plugin, on_ui: Ui, o: h.HeliOption) c_int {
        const key = std.mem.span(o.key);
        const v: i64 = switch (o.kind) {
            h.HELI_OPTION_BOOL => @intFromBool(config.getBool(on_ui, self.name, key) orelse return o.default_value),
            else => config.getInt(on_ui, self.name, key) orelse return o.default_value,
        };
        return switch (o.kind) {
            h.HELI_OPTION_INT => @intCast(std.math.clamp(v, o.min, o.max)),
            // A choice that a newer version dropped falls back to the default.
            h.HELI_OPTION_SELECT => if (v >= 0 and v < choiceCount(o)) @intCast(v) else o.default_value,
            else => @intCast(v),
        };
    }

    pub fn string(self: Plugin, on_ui: Ui, o: h.HeliOption) []const u8 {
        return config.getString(on_ui, self.name, std.mem.span(o.key)) orelse if (o.default_string) |d| std.mem.span(d) else "";
    }

    pub fn setOption(self: *const Plugin, on_ui: Ui, o: h.HeliOption, value: std.json.Value) void {
        config.set(on_ui, self.name, std.mem.span(o.key), value);
        self.optionsChanged();
        updateEmbeds(on_ui);
    }

    fn optionsChanged(self: *const Plugin) void {
        const f = (self.raw orelse return).options_changed orelse return;
        if (self.failed) return;
        const before = calling;
        calling = index(self);
        defer calling = before;
        f(&api);
    }
};

pub fn choiceCount(o: h.HeliOption) usize {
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

pub fn end(on_ui: Ui, i: usize) void {
    const p = &list[i];
    p.count = watch.rules().len - p.first;
    const default = if (p.raw) |r| r.enabled_by_default != 0 else true;
    p.apply(config.getBool(on_ui, p.name, "enabled") orelse default);
}

/// The plugin whose code is running on the UI thread.
var calling: ?usize = null;
/// The same on a worker thread, for log lines.
threadlocal var editing: ?usize = null;

fn startPlugin(on_ui: Ui, p: *const h.HeliPlugin, from: []const u8) void {
    const name = std.mem.span(p.name orelse return);
    if (p.api_version != h.HELICORD_API_VERSION) {
        log.info("plugins: {s} ({s}) is for API {d}, the core has {d}; not loaded", .{ name, from, p.api_version, h.HELICORD_API_VERSION });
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
    end(on_ui, i);
    if (rc != 0) {
        list[i].failed = true;
        list[i].apply(false);
        log.info("plugins: {s} ({s}) failed to start ({d}); turned off", .{ name, from, rc });
        return;
    }
    list[i].optionsChanged();
    log.info("plugins: {s} ({s}, {d} rules) is {s}", .{ name, from, list[i].count, if (list[i].on) "on" else "off" });
}

var author_text: [128][96]u8 = undefined;

fn joinAuthors(i: usize, authors: [*c]const h.HeliAuthor) []const u8 {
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
pub fn startAll(on_ui: Ui) void {
    for (@import("bundled_plugins").list) |b| startPlugin(on_ui, b.plugin, "built in");
    loadFolder(on_ui);
    updateEmbeds(on_ui);
    input.listen(.{ .mouse = &mouse });
    tooltip.start(on_ui, &currentTip);
}

// ---- Events --------------------------------------------------------------

fn takesEvents(p: *const Plugin) bool {
    const r = p.raw orelse return false;
    return !p.failed and r.event != null and r.events != null and (p.isOn() or r.events_when_off != 0);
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
    for (list[0..count]) |*p| if (p.isOn() and takesEvents(p) and p.raw.?.edit_event != null and asksFor(p, name)) return true;
    return false;
}

/// On Discord's worker threads. Plugins don't get the API here.
pub fn editEvent(name: []const u8, json: []u8) void {
    for (list[0..count], 0..) |*p, i| {
        if (!p.isOn() or !takesEvents(p) or !asksFor(p, name)) continue;
        const f = p.raw.?.edit_event orelse continue;
        editing = i;
        defer editing = null;
        f(name.ptr, name.len, json.ptr, json.len);
    }
}

pub fn deliverEvent(on_ui: Ui, e: *const events.Event) void {
    if (std.mem.eql(u8, e.name, "READY_SUPPLEMENTAL")) user_settings.forgetOwnId(on_ui);
    const ev: h.HeliEvent = .{ .name = e.name.ptr, .json = e.json.ptr, .json_len = e.json.len, .sequence = e.sequence };
    for (list[0..count], 0..) |*p, i| {
        if (!takesEvents(p) or !asksFor(p, e.name)) continue;
        calling = i;
        defer calling = null;
        p.raw.?.event.?(&api, &ev);
    }
}

/// Whether a plugin wants to keep quiet that you're typing.
pub fn hidesTyping(_: Ui, channel: u64) bool {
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

pub fn composing(_: Ui, channel: u64, text: []const u8) void {
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).composing orelse continue;
        if (!p.on or p.failed) continue;
        calling = i;
        defer calling = null;
        f(&api, channel, text.ptr, text.len);
    }
}

/// On a worker thread, like editEvent. Returns the new length.
pub fn editMessage(room: []u8, before: usize) usize {
    var len = before;
    for (list[0..count], 0..) |*p, i| {
        const r = p.raw orelse continue;
        const f = r.edit_message orelse continue;
        if (!p.isOn() or p.failed or len == 0) continue;
        editing = i;
        defer editing = null;
        len = @min(room.len, f(room.ptr, len, room.len));
    }
    return len;
}

/// Whether a plugin trusts a link you clicked, on any thread.
pub fn trustsLink(url: []const u8) bool {
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).trusts_link orelse continue;
        if (!p.isOn() or p.failed) continue;
        editing = i;
        defer editing = null;
        if (f(url.ptr, url.len) != 0) return true;
    }
    return false;
}

/// Whether a plugin opened a link instead of Discord, on any thread.
pub fn opensLink(url: []const u8) bool {
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).opens_link orelse continue;
        if (!p.isOn() or p.failed) continue;
        editing = i;
        defer editing = null;
        if (f(url.ptr, url.len) != 0) return true;
    }
    return false;
}

/// Whether a plugin wants Discord not to do something, on any thread.
pub fn blocks(what: [:0]const u8) bool {
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).blocks orelse continue;
        if (!p.isOn() or p.failed) continue;
        editing = i;
        defer editing = null;
        if (f(what.ptr) != 0) return true;
    }
    return false;
}

/// On a worker thread. Returns the new length.
pub fn editCommand(room: []u8, before: usize) usize {
    var len = before;
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).edit_command orelse continue;
        if (!p.isOn() or p.failed or len == 0) continue;
        editing = i;
        defer editing = null;
        len = @min(room.len, f(room.ptr, len, room.len));
    }
    return len;
}

/// One of Discord's sounds is about to play, on any thread. False to not play it.
pub fn sound(name: []const u8, volume: *f32) bool {
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).sound orelse continue;
        if (!p.isOn() or p.failed) continue;
        editing = i;
        defer editing = null;
        if (f(name.ptr, name.len, volume) == 0) return false;
    }
    return true;
}

/// On a worker thread too, for every message.
pub fn editFlags(before: u32) u32 {
    var flags = before;
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).edit_flags orelse continue;
        if (!p.isOn() or p.failed) continue;
        editing = i;
        defer editing = null;
        flags = f(flags);
    }
    return flags;
}

/// Put together what plugins want to run in embedded players.
fn updateEmbeds(on_ui: Ui) void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(buf[0..@min(buf.len, embeds.room())]);
    for (list[0..count], 0..) |*p, i| {
        const f = (p.raw orelse continue).embed_script orelse continue;
        if (!p.on or p.failed) continue;
        const before = calling;
        calling = i;
        defer calling = before;
        const script = std.mem.span(f(&api) orelse continue);
        if (w.buffered().len + script.len + 1 > w.buffer.len) {
            log.info("plugins: {s}: no room for its script in embedded players", .{p.name});
            continue;
        }
        w.print("{s}\n", .{script}) catch unreachable;
    }
    embeds.set(on_ui, w.buffered());
}

// ---- The API table -------------------------------------------------------

/// What plugins get. Every function in the header is in one of the two structs
/// below; one that's in neither doesn't compile.
const api: h.HeliApi = blk: {
    var t: h.HeliApi = .{ .version = h.HELICORD_API_VERSION, .size = @sizeOf(h.HeliApi) };
    for (@typeInfo(h.HeliApi).@"struct".field_names) |name| {
        if (@hasDecl(on_ui_thread, name)) {
            @field(t, name) = checked(name);
        } else if (@hasDecl(on_any_thread, name)) {
            @field(t, name) = &@field(on_any_thread, name);
        } else if (@typeInfo(@FieldType(h.HeliApi, name)) == .optional) {
            @compileError("api->" ++ name ++ ": put it in on_ui_thread or on_any_thread");
        }
    }
    break :blk t;
};

/// These take a Ui first. The header's C functions are made from them, with
/// the check that gets it.
const on_ui_thread = struct {
    pub const add_element = addElement;
    pub const add_menu_item = addMenuItem;
    pub const hide = apiHide;
    pub const hovered = apiHovered;
    pub const rect = apiRect;
    pub const text = apiText;
    pub const get_user_setting = getUserSetting;
    pub const set_user_setting = setUserSetting;
    pub const redraw = apiRedraw;
    pub const svg = apiSvg;
    pub const element_key = elementKey;
    pub const element_size = elementSize;
    pub const current_user = currentUser;
    pub const text_styled = textStyled;
    pub const text_width = textWidth;
    pub const option_int = optionInt;
    pub const option_string = optionString;
    pub const set_option_int = setOptionInt;
    pub const set_timer = setTimer;
    pub const current_guild = currentGuild;
    pub const current_channel = currentChannel;
    pub const dm_user = dmUser;
};

const on_any_thread = struct {
    pub const log = apiLog;
    pub const theme_color = themeColor;
    pub const now_ms = nowMs;
    pub const unix_time = unixTime;
    pub const local_offset = localOffset;
    pub const open_url = openUrl;
    pub const say = apiSay;
};

/// What a call from the wrong thread returns, where 0 would mean something.
const refusal = struct {
    pub const get_user_setting = -1;
    pub const set_user_setting = -1;
    pub const set_timer = -1;
    pub const hide = -1;
    pub const add_menu_item = -1;
    pub const option_string = "";
};

/// The C function for `on_ui_thread.<name>`: from any other thread it logs
/// that and does nothing.
fn checked(comptime name: []const u8) @FieldType(h.HeliApi, name) {
    const f = @field(on_ui_thread, name);
    const info = @typeInfo(@typeInfo(@typeInfo(@FieldType(h.HeliApi, name)).optional.child).pointer.child).@"fn";
    const R = info.return_type.?;
    const other: R = if (@hasDecl(refusal, name)) @field(refusal, name) else std.mem.zeroes(R);
    const P = info.param_types;
    // Zig can't make a function with a computed number of parameters.
    return switch (P.len) {
        0 => &struct {
            fn call() callconv(.c) R {
                return f(uiFor(name) orelse return other);
            }
        }.call,
        1 => &struct {
            fn call(a0: P[0].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0);
            }
        }.call,
        2 => &struct {
            fn call(a0: P[0].?, a1: P[1].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1);
            }
        }.call,
        3 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1, a2);
            }
        }.call,
        4 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1, a2, a3);
            }
        }.call,
        5 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1, a2, a3, a4);
            }
        }.call,
        6 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?, a5: P[5].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1, a2, a3, a4, a5);
            }
        }.call,
        7 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?, a5: P[5].?, a6: P[6].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1, a2, a3, a4, a5, a6);
            }
        }.call,
        8 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?, a5: P[5].?, a6: P[6].?, a7: P[7].?) callconv(.c) R {
                return f(uiFor(name) orelse return other, a0, a1, a2, a3, a4, a5, a6, a7);
            }
        }.call,
        else => @compileError("api->" ++ name ++ ": more parameters than checked() has cases for"),
    };
}

/// The plugin API's way to a Ui.
fn uiFor(comptime name: []const u8) ?Ui {
    if (thread.current()) |on_ui| return on_ui;
    const Once = struct {
        var logged: std.atomic.Value(bool) = .init(false);
        const function = name; // a flag for each function
    };
    if (!Once.logged.swap(true, .monotonic))
        log.info("{s}: api->{s} called off the UI thread, ignored", .{ if (editing) |i| list[i].name else "a plugin", Once.function });
    return null;
}

test "plugins can only use the API on the UI thread" {
    defer thread.started();
    _ = thread.starting();
    try std.testing.expectEqual(watch.current_guild, api.current_guild.?());
    thread.started();
    watch.current_guild = 5;
    defer watch.current_guild = 0;
    try std.testing.expectEqual(0, api.current_guild.?());
    try std.testing.expectEqual(-1, api.get_user_setting.?("status.show_current_game"));
    try std.testing.expectEqualStrings("", std.mem.span(api.option_string.?("x")));
    try std.testing.expect(api.now_ms.?() > 0);
}

fn elementKey(_: Ui, e: ?*h.HeliElement) u64 {
    const el: *Instance = @ptrCast(@alignCast(e orelse return 0));
    return el.key;
}

fn elementSize(_: Ui, e: ?*h.HeliElement, w: [*c]f32, hh: [*c]f32) void {
    const el: *Instance = @ptrCast(@alignCast(e orelse return));
    w.* = el.base.bounds.w;
    hh.* = el.base.bounds.h;
}

fn textStyled(_: Ui, d: ?*h.HeliDraw, x: f32, y: f32, s: [*c]const u8, c: h.HeliColor, size: f32, weight: f32) void {
    ui_text.face(size, weight).draw(painter(d), x, y, std.mem.span(s), color(c));
}

fn textWidth(_: Ui, s: [*c]const u8, size: f32, weight: f32) f32 {
    return ui_text.face(size, weight).width(std.mem.span(s));
}

fn findOption(key: [*c]const u8) ?struct { p: *Plugin, o: h.HeliOption } {
    const p = &list[calling orelse return null];
    for (0..p.optionCount()) |i| {
        const o = p.options[i];
        if (std.mem.orderZ(u8, o.key, key) == .eq) return .{ .p = p, .o = o };
    }
    return null;
}

fn optionInt(on_ui: Ui, key: [*c]const u8) c_int {
    const f = findOption(key) orelse return 0;
    return f.p.int(on_ui, f.o);
}

fn setOptionInt(on_ui: Ui, key: [*c]const u8, value: c_int) void {
    const f = findOption(key) orelse return;
    switch (f.o.kind) {
        h.HELI_OPTION_BOOL => f.p.setOption(on_ui, f.o, .{ .bool = value != 0 }),
        h.HELI_OPTION_INT, h.HELI_OPTION_SELECT => f.p.setOption(on_ui, f.o, .{ .integer = value }),
        else => {},
    }
}

/// Strings in the settings tree aren't NUL-terminated, so they're handed out
/// as copies, the last few of which stay valid.
var strings: [16][1024]u8 = undefined;
var next_string: usize = 0;

fn optionString(on_ui: Ui, key: [*c]const u8) [*c]const u8 {
    const f = findOption(key) orelse return "";
    const s = f.p.string(on_ui, f.o);
    const buf = &strings[next_string];
    next_string = (next_string + 1) % strings.len;
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return buf;
}

const TimerFn = *const fn (user: ?*anyopaque, a: [*c]const h.HeliApi) callconv(.c) void;
const Pending = struct { f: ?TimerFn = null, plugin: usize = 0 };
var pending: [64]Pending = @splat(.{});

fn setTimer(on_ui: Ui, ms: u32, f: ?TimerFn, user: ?*anyopaque) c_int {
    const plugin = calling orelse return -1;
    for (&pending, 0..) |*p, i| {
        if (p.f != null) continue;
        if (!ui_thread.after(on_ui, ms, i, user, &runTimer)) return -1;
        p.* = .{ .f = f orelse return -1, .plugin = plugin };
        return 0;
    }
    return -1;
}

fn runTimer(_: Ui, i: usize, user: ?*anyopaque) void {
    const p = pending[i];
    pending[i] = .{};
    const f = p.f orelse return;
    if (!list[p.plugin].on) return;
    calling = p.plugin;
    defer calling = null;
    f(user, &api);
}

fn currentUser(on_ui: Ui) u64 {
    return user_settings.ownId(on_ui);
}

fn nowMs() callconv(.c) u64 {
    return os.now();
}

fn unixTime() callconv(.c) i64 {
    return os.unixTime();
}

fn openUrl(url: [*c]const u8) callconv(.c) c_int {
    return if (os.openUrl(std.mem.span(url))) 0 else -1;
}

fn apiSay(what: [*c]const u8, voice: [*c]const u8, volume: f32, rate: f32) callconv(.c) c_int {
    // A plugin with events_when_off would have to keep track of it itself.
    if (if (thread.current() != null) calling else editing) |i| if (!list[i].isOn()) return -1;
    return if (speech.say(.{ .text = std.mem.span(what), .voice = std.mem.span(voice), .volume = volume, .rate = rate })) 0 else -1;
}

fn localOffset(at: i64) callconv(.c) i64 {
    return os.localOffset(at);
}

fn currentGuild(_: Ui) u64 {
    return watch.current_guild;
}

fn currentChannel(_: Ui) u64 {
    return watch.current_channel;
}

fn dmUser(on_ui: Ui, channel: u64) u64 {
    return watch.dmUser(on_ui, channel) orelse 0;
}

fn apiSvg(_: Ui, d: ?*h.HeliDraw, x: f32, y: f32, w: f32, hh: f32, source: [*c]const u8, c: h.HeliColor) void {
    painter(d).svg(x, y, w, hh, std.mem.span(source), color(c));
}

fn themeColor(which: h.HeliThemeColor) callconv(.c) h.HeliColor {
    return switch (which) {
        h.HELI_COLOR_ICON => theme.icon,
        h.HELI_COLOR_ICON_HOVER => theme.icon_hover,
        h.HELI_COLOR_DANGER => theme.danger,
        h.HELI_COLOR_HOVER_BG => theme.hover_bg,
        h.HELI_COLOR_TEXT => theme.text,
        h.HELI_COLOR_TEXT_MUTED => theme.text_muted,
        h.HELI_COLOR_ONLINE => theme.online,
        h.HELI_COLOR_IDLE => theme.idle,
        h.HELI_COLOR_DND => theme.dnd,
        h.HELI_COLOR_OFFLINE => theme.offline,
        else => 0xff00ffff,
    };
}

fn apiLog(message: [*c]const u8) callconv(.c) void {
    const i = if (thread.current() != null) calling else editing;
    const who = if (i) |n| list[n].name else "plugin";
    log.info("{s}: {s}", .{ who, std.mem.span(message) });
}

fn color(c: h.HeliColor) element.Hsla {
    return theme.hsla(c);
}

fn painter(d: ?*h.HeliDraw) *element.Painter {
    return @ptrCast(@alignCast(d.?));
}

fn apiRect(_: Ui, d: ?*h.HeliDraw, x: f32, y: f32, w: f32, hh: f32, c: h.HeliColor, radius: f32) void {
    painter(d).rect(x, y, w, hh, color(c), radius);
}

fn apiText(_: Ui, d: ?*h.HeliDraw, x: f32, y: f32, s: [*c]const u8, c: h.HeliColor) void {
    ui_text.body.draw(painter(d), x, y, std.mem.span(s), color(c));
}

fn getUserSetting(on_ui: Ui, name: [*c]const u8) c_int {
    const kind = user_settings.kindOf(std.mem.span(name)) orelse return -1;
    const v = user_settings.get(on_ui, kind) orelse return -1;
    return @intFromBool(v);
}

fn setUserSetting(on_ui: Ui, name: [*c]const u8, value: c_int) c_int {
    const kind = user_settings.kindOf(std.mem.span(name)) orelse return -1;
    return if (user_settings.set(on_ui, kind, value != 0)) 0 else -1;
}

fn apiRedraw(on_ui: Ui) void {
    if (calling) |i| views.redraw(on_ui, &list[i].seen) else input.redraw(on_ui);
}

// ---- Elements ------------------------------------------------------------

/// What a plugin passed to add_element.
const Template = struct {
    desc: h.HeliElementDesc,
    plugin: usize,
    /// Whether where it first showed up is in the log.
    placed: bool = false,
    /// From its slot (slots.Place).
    beside: bool = false,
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

    pub fn beside(self: *Instance) bool {
        return self.of.beside;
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
fn makeInstance(_: Ui, ctx: usize, key: u64) ?element.AnyElement {
    const t = &templates[ctx];
    views.note(&list[t.plugin].seen, watch.window);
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

const MenuItem = struct { item: h.HeliMenuItem, plugin: usize };
var menu_items: [32]MenuItem = undefined;
var menu_item_count: usize = 0;

fn addMenuItem(on_ui: Ui, item: [*c]const h.HeliMenuItem) c_int {
    const plugin = calling orelse return -1;
    if (item == null or menu_item_count == menu_items.len) return -1;
    const i = item.*;
    const menu = std.mem.span(i.menu);
    const kind = std.meta.stringToEnum(menus.Kind, menu) orelse {
        log.info("plugins: {s}: no menu \"{s}\"", .{ list[plugin].name, menu });
        return -1;
    };
    menu_items[menu_item_count] = .{ .item = i, .plugin = plugin };
    if (!menus.add(on_ui, .{
        .kind = kind,
        .label = std.mem.span(i.label),
        .icon = if (i.icon) |s| std.mem.span(s) else "",
        .danger = i.danger != 0,
        .ctx = menu_item_count,
        .shown = &menuItemShown,
        .click = &menuItemClicked,
    })) return -1;
    menu_item_count += 1;
    return 0;
}

fn menuItemShown(_: Ui, ctx: usize, key: u64) bool {
    const m = &menu_items[ctx];
    if (!list[m.plugin].on or list[m.plugin].failed) return false;
    const f = m.item.shown orelse return true;
    calling = m.plugin;
    defer calling = null;
    return f(m.item.user, &api, key) != 0;
}

fn menuItemClicked(_: Ui, ctx: usize, key: u64) void {
    const m = &menu_items[ctx];
    const f = m.item.click orelse return;
    calling = m.plugin;
    defer calling = null;
    f(m.item.user, &api, key);
}

const HiddenFn = *const fn (user: ?*anyopaque, a: [*c]const h.HeliApi, key: u64) callconv(.c) c_int;
/// What a plugin passed to hide.
const Hidden = struct {
    f: ?HiddenFn,
    user: ?*anyopaque,
    plugin: usize,
    selector: [128]u8 = undefined,
    steps: [16]watch.Step = undefined,
};
var hidden: [32]Hidden = undefined;
var hidden_count: usize = 0;

fn apiHide(on_ui: Ui, where: [*c]const u8, f: ?HiddenFn, user: ?*anyopaque) c_int {
    const plugin = calling orelse return -1;
    if (hidden_count == hidden.len) return -1;
    const e = &hidden[hidden_count];
    e.* = .{ .f = f, .user = user, .plugin = plugin };
    const sel, _ = place(std.mem.span(where), &e.selector, &e.steps) orelse return -1;
    _ = watch.add(on_ui, .{ .selector = sel, .add = .{ .hide = .{ .ctx = hidden_count, .hidden = &isHidden } } }) orelse return -1;
    hidden_count += 1;
    return 0;
}

fn isHidden(_: Ui, ctx: usize, key: u64) bool {
    const e = &hidden[ctx];
    const f = e.f orelse return true;
    calling = e.plugin;
    defer calling = null;
    return f(e.user, &api, key) != 0;
}

/// The slot called `text`, or the raw selector it is (for trying things out).
/// Logs what's wrong with it.
fn place(text: []const u8, buf: []u8, steps: []watch.Step) ?struct { watch.Selector, ?slots.Place } {
    const name = list[calling.?].name;
    if (text.len > 0 and text[0] == '#') {
        if (text.len > buf.len) return null;
        @memcpy(buf[0..text.len], text);
        if (watch.Selector.parseRuntime(buf[0..text.len], steps)) |sel| return .{ sel, null };
        log.info("plugins: {s}: bad selector \"{s}\"", .{ name, text });
        return null;
    }
    if (slots.get(text)) |s| return .{ s.selector, s.place };
    log.info("plugins: {s}: no slot \"{s}\" on this build", .{ name, text });
    return null;
}

fn addElement(on_ui: Ui, where: [*c]const u8, desc: [*c]const h.HeliElementDesc) ?*h.HeliElement {
    const plugin = calling orelse return null;
    if (template_count == templates.len or desc == null) return null;
    const t = &templates[template_count];
    t.* = .{ .desc = desc.*, .plugin = plugin };
    const sel, const at = place(std.mem.span(where), &t.selector, &t.steps) orelse return null;
    if (at == .itself) {
        log.info("plugins: {s}: \"{s}\" can only be hidden", .{ list[plugin].name, std.mem.span(where) });
        return null;
    }
    t.beside = at == .beside;
    const first = if (at) |p| p == .first else desc.*.prepend != 0;
    _ = watch.add(on_ui, .{ .selector = sel, .add = .{ .keyed = .{ .ctx = template_count, .make = &makeInstance } }, .prepend = first }) orelse return null;
    template_count += 1;
    return @ptrCast(t);
}

fn apiHovered(_: Ui, e: ?*h.HeliElement) c_int {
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

var tip: h.HeliTooltip = undefined;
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

fn mouse(_: Ui, kind: input.Kind, at: [2]f32) bool {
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

// ---- Libraries in the plugins folder ---------------------------------------

fn loadFolder(on_ui: Ui) void {
    var path: os.PathBuffer = undefined;
    os.eachFile(os.beside(&path, "plugins") orelse return, os.library_suffix, on_ui, loadLibrary);
}

fn loadLibrary(on_ui: Ui, name: []const u8) void {
    var path: os.PathBuffer = undefined;
    var in_folder: [800]u8 = undefined;
    const file = std.fmt.bufPrint(&in_folder, "plugins/{s}", .{name}) catch return;
    const library = os.Library.open(os.beside(&path, file) orelse return) orelse {
        log.info("plugins: could not load {s}", .{name});
        return;
    };
    const entry: *const fn () callconv(.c) [*c]const h.HeliPlugin = @ptrCast(library.symbol("helicord_plugin") orelse {
        log.info("plugins: {s} has no helicord_plugin export", .{name});
        return;
    });
    const p = entry() orelse return;
    startPlugin(on_ui, p, name);
}

test "bundled plugins carry their metadata" {
    const bundled = @import("bundled_plugins").list;
    try std.testing.expect(bundled.len > 0);
    for (bundled) |b| {
        try std.testing.expectEqual(@as(u32, h.HELICORD_API_VERSION), b.plugin.api_version);
        try std.testing.expect(b.plugin.name != null and b.plugin.description != null);
        try std.testing.expect(b.plugin.authors != null and b.plugin.authors[0].name != null);
    }
    for (bundled) |b| if (std.mem.eql(u8, b.id, "gameActivityToggle"))
        try std.testing.expectEqualStrings("Nuckyz, RuukuLada, bep", joinAuthors(0, b.plugin.authors));
}
