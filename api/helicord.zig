//! The plugin API for Zig plugins: api/helicord.h translated, with Zig names
//! and thin wrappers. Same ABI as a C plugin, so the boundary between a
//! plugin and the core stays the header. Plugins import only this (and
//! "devs"), never the core's own files.

const c = @import("helicord_h");

pub const api_version = c.HELICORD_API_VERSION;
pub const Plugin = c.HeliPlugin;
pub const Author = c.HeliAuthor;
pub const ElementDesc = c.HeliElementDesc;
pub const MenuItem = c.HeliMenuItem;
pub const Element = c.HeliElement;
pub const Draw = c.HeliDraw;
pub const Color = c.HeliColor;
pub const Event = c.HeliEvent;
pub const Option = c.HeliOption;
pub const RawApi = c.HeliApi;
pub const ApiPtr = [*c]const RawApi;

pub const ThemeColor = enum(c_int) {
    icon = c.HELI_COLOR_ICON,
    icon_hover = c.HELI_COLOR_ICON_HOVER,
    danger = c.HELI_COLOR_DANGER,
    hover_bg = c.HELI_COLOR_HOVER_BG,
    text = c.HELI_COLOR_TEXT,
    text_muted = c.HELI_COLOR_TEXT_MUTED,
    online = c.HELI_COLOR_ONLINE,
    idle = c.HELI_COLOR_IDLE,
    dnd = c.HELI_COLOR_DND,
    offline = c.HELI_COLOR_OFFLINE,
};

/// Callback types, as the header declares them.
pub const DrawFn = fn (user: ?*anyopaque, api: ApiPtr, self: ?*Element, d: ?*Draw) callconv(.c) void;
pub const ClickFn = fn (user: ?*anyopaque, api: ApiPtr, self: ?*Element) callconv(.c) void;
pub const MeasureFn = fn (user: ?*anyopaque, api: ApiPtr, key: u64, width: [*c]f32, height: [*c]f32) callconv(.c) c_int;
pub const Tooltip = c.HeliTooltip;
pub const TooltipFn = fn (user: ?*anyopaque, api: ApiPtr, self: ?*Element, tip: [*c]Tooltip) callconv(.c) c_int;
pub const EventFn = fn (api: ApiPtr, e: [*c]const Event) callconv(.c) void;
pub const EditEventFn = fn (name: [*c]const u8, name_len: usize, json: [*c]u8, json_len: usize) callconv(.c) void;
pub const TimerFn = fn (user: ?*anyopaque, api: ApiPtr) callconv(.c) void;
pub const HiddenFn = fn (user: ?*anyopaque, api: ApiPtr, key: u64) callconv(.c) c_int;
pub const StartFn = fn (api: ApiPtr) callconv(.c) c_int;

/// `Plugin.authors`: the list with its terminating empty entry.
pub fn authors(comptime list: []const Author) [*c]const Author {
    const all = comptime list[0..list.len].* ++ [_]Author{.{ .name = null, .discord_id = 0 }};
    return &all;
}

/// `Plugin.tags`: the list with its terminating null.
pub fn tags(comptime list: []const [*:0]const u8) [*c]const [*c]const u8 {
    const all = comptime blk: {
        var out: [list.len + 1][*c]const u8 = undefined;
        for (list, 0..) |t, i| out[i] = t;
        out[list.len] = null;
        break :blk out;
    };
    return &all;
}

/// An event's payload as a `T`, ignoring fields `T` doesn't have. Ids are
/// strings in JSON; `id` reads them. Null if it doesn't fit.
pub fn payload(comptime T: type, arena: @import("std").mem.Allocator, e: [*c]const Event) ?T {
    const json = @import("std").json;
    const text = e[0].json[0..e[0].json_len];
    return json.parseFromSliceLeaky(T, arena, text, .{ .ignore_unknown_fields = true }) catch null;
}

/// Fill in a tooltip's text.
pub fn setTooltip(tip: [*c]Tooltip, comptime fmt: []const u8, args: anytype) void {
    const buf: *[512]u8 = @ptrCast(&tip[0].text);
    _ = @import("std").fmt.bufPrintSentinel(buf, fmt, args, 0) catch {
        buf[buf.len - 1] = 0;
    };
}

pub fn id(s: []const u8) u64 {
    return @import("std").fmt.parseInt(u64, s, 10) catch 0;
}

pub fn isEvent(e: [*c]const Event, name: []const u8) bool {
    return @import("std").mem.eql(u8, @import("std").mem.span(e[0].name), name);
}

/// `Plugin.events`.
pub const events = tags;

/// `Plugin.options`: the list with its terminating empty entry.
pub fn options(comptime list: []const Option) [*c]const Option {
    const all = comptime list[0..list.len].* ++ [_]Option{@import("std").mem.zeroes(Option)};
    return &all;
}

pub fn boolOption(key: [*:0]const u8, description: [*:0]const u8, default: bool) Option {
    var o = @import("std").mem.zeroes(Option);
    o.key = key;
    o.description = description;
    o.kind = c.HELI_OPTION_BOOL;
    o.default_value = @intFromBool(default);
    return o;
}

pub fn intOption(key: [*:0]const u8, description: [*:0]const u8, default: c_int, min: c_int, max: c_int) Option {
    var o = @import("std").mem.zeroes(Option);
    o.key = key;
    o.description = description;
    o.kind = c.HELI_OPTION_INT;
    o.default_value = default;
    o.min = min;
    o.max = max;
    return o;
}

/// `default` is an index into `choices`.
pub fn selectOption(comptime key: [*:0]const u8, comptime description: [*:0]const u8, default: c_int, comptime choices: []const [*:0]const u8) Option {
    var o = @import("std").mem.zeroes(Option);
    o.key = key;
    o.description = description;
    o.kind = c.HELI_OPTION_SELECT;
    o.default_value = default;
    o.choices = tags(choices);
    return o;
}

pub fn stringOption(key: [*:0]const u8, description: [*:0]const u8, default: [*:0]const u8) Option {
    var o = @import("std").mem.zeroes(Option);
    o.key = key;
    o.description = description;
    o.kind = c.HELI_OPTION_STRING;
    o.default_string = default;
    return o;
}

/// For what options_changed leaves to edit_message and edit_event, which run
/// on other threads. Held for a copy or a short scan, so spinning is enough.
pub const Lock = struct {
    held: @import("std").atomic.Value(bool) = .init(false),

    pub fn lock(l: *Lock) void {
        while (l.held.swap(true, .acquire)) @import("std").atomic.spinLoopHint();
    }

    pub fn unlock(l: *Lock) void {
        l.held.store(false, .release);
    }
};

/// The API table with Zig-style calls: `Api.of(api).log("hi")`.
pub const Api = struct {
    raw: *const RawApi,

    pub fn of(api: ApiPtr) Api {
        return .{ .raw = api };
    }

    pub fn log(a: Api, message: [*:0]const u8) void {
        a.raw.log.?(message);
    }

    /// `where` is a slot name ("user_area") or a raw selector; see the header.
    pub fn addElement(a: Api, where: [*:0]const u8, desc: *const ElementDesc) ?*Element {
        return a.raw.add_element.?(where, desc);
    }

    /// Hide a part of Discord's UI, always or where `hidden` says so.
    pub fn hide(a: Api, where: [*:0]const u8, hidden: ?*const HiddenFn, user: ?*anyopaque) bool {
        return a.raw.hide.?(where, hidden, user) == 0;
    }

    pub fn hovered(a: Api, e: ?*Element) bool {
        return a.raw.hovered.?(e) != 0;
    }

    pub fn rect(a: Api, d: ?*Draw, x: f32, y: f32, w: f32, h: f32, color: Color, radius: f32) void {
        a.raw.rect.?(d, x, y, w, h, color, radius);
    }

    pub fn text(a: Api, d: ?*Draw, x: f32, y: f32, s: [*:0]const u8, color: Color) void {
        a.raw.text.?(d, x, y, s, color);
    }

    /// null if the setting is unknown on this build or not available yet.
    pub fn getUserSetting(a: Api, name: [*:0]const u8) ?bool {
        const v = a.raw.get_user_setting.?(name);
        return if (v < 0) null else v != 0;
    }

    pub fn setUserSetting(a: Api, name: [*:0]const u8, value: bool) bool {
        return a.raw.set_user_setting.?(name, @intFromBool(value)) == 0;
    }

    pub fn redraw(a: Api) void {
        a.raw.redraw.?();
    }

    /// An SVG document in one color, fit and centered in the box.
    pub fn svg(a: Api, d: ?*Draw, x: f32, y: f32, w: f32, h: f32, source: [*:0]const u8, color: Color) void {
        a.raw.svg.?(d, x, y, w, h, source, color);
    }

    pub fn themeColor(a: Api, which: ThemeColor) Color {
        return a.raw.theme_color.?(@intCast(@backingInt(which)));
    }

    pub fn elementSize(a: Api, e: ?*Element) [2]f32 {
        var s: [2]f32 = .{ 0, 0 };
        a.raw.element_size.?(e, &s[0], &s[1]);
        return s;
    }

    pub fn elementKey(a: Api, e: ?*Element) u64 {
        return a.raw.element_key.?(e);
    }

    pub fn textStyled(a: Api, d: ?*Draw, x: f32, y: f32, s: [*:0]const u8, color: Color, size: f32, weight: f32) void {
        a.raw.text_styled.?(d, x, y, s, color, size, weight);
    }

    pub fn textWidth(a: Api, s: [*:0]const u8, size: f32, weight: f32) f32 {
        return a.raw.text_width.?(s, size, weight);
    }

    pub fn optionBool(a: Api, key: [*:0]const u8) bool {
        return a.raw.option_int.?(key) != 0;
    }

    /// Change one of the plugin's own options.
    pub fn setOptionBool(a: Api, key: [*:0]const u8, value: bool) void {
        a.raw.set_option_int.?(key, @intFromBool(value));
    }

    pub fn optionInt(a: Api, key: [*:0]const u8) c_int {
        return a.raw.option_int.?(key);
    }

    pub fn optionString(a: Api, key: [*:0]const u8) []const u8 {
        return @import("std").mem.span(a.raw.option_string.?(key));
    }

    pub fn setTimer(a: Api, ms: u32, f: *const TimerFn, user: ?*anyopaque) bool {
        return a.raw.set_timer.?(ms, f, user) == 0;
    }

    /// You, or 0 while that isn't known yet.
    pub fn currentUser(a: Api) u64 {
        return a.raw.current_user.?();
    }

    /// The other user in a DM, if its row has been on screen.
    pub fn dmUser(a: Api, channel: u64) ?u64 {
        const user = a.raw.dm_user.?(channel);
        return if (user == 0) null else user;
    }

    /// A clock that only goes forward.
    pub fn nowMs(a: Api) u64 {
        return a.raw.now_ms.?();
    }

    pub fn unixTime(a: Api) i64 {
        return a.raw.unix_time.?();
    }

    pub fn localOffset(a: Api, at: i64) i64 {
        return a.raw.local_offset.?(at);
    }

    /// Add an item to a context menu, while the plugin is on.
    pub fn addMenuItem(a: Api, item: MenuItem) bool {
        return a.raw.add_menu_item.?(&item) == 0;
    }

    /// Open a link in the app for its scheme, if there is one.
    pub fn openUrl(a: Api, url: [*:0]const u8) bool {
        return a.raw.open_url.?(url) == 0;
    }

    /// Say something with the system's voices. An empty voice is the default.
    pub fn say(a: Api, what: [*:0]const u8, voice: [*:0]const u8, volume: f32, rate: f32) bool {
        return a.raw.say.?(what, voice, volume, rate) == 0;
    }

    pub fn currentGuild(a: Api) u64 {
        return a.raw.current_guild.?();
    }

    pub fn currentChannel(a: Api) u64 {
        return a.raw.current_channel.?();
    }
};
