//! Build files: which addresses and offsets the core uses on one Discord build.
//!
//! `Build` is the schema: every entry the core needs, as a Zig struct. A build
//! file (builds/<version>.toml, builds/linux-x64/ for Linux) holds their numbers; core/entries.toml says what
//! each one is and how to find it again.
//!
//! The same parser runs in two places:
//! - at compile time over the build files shipped in the library (`known`), so a
//!   missing or misspelled entry is a compile error, not a crash in Discord;
//! - at runtime over build files the user's machine regenerated for a newer
//!   Discord (`parse`), where a missing entry is an error the caller logs.
//!
//! The TOML subset is what build files use: `[a.b]` tables, `key = integer`,
//! `key = "string"`, comments. Anything that needs more than data belongs in
//! Zig, not in a build file.

const std = @import("std");
const builtin = @import("builtin");
const build_id = @import("build_id");
const build_files = @import("build_files");

/// A function entry or an instruction (kind "fn", "site", "data").
pub const Addr = struct {
    va: u64 = unset,

    /// Only a partial build file leaves one out.
    pub fn known(a: Addr) bool {
        return a.va != unset;
    }
};

/// A struct field offset or other constant (kind "field").
pub const Value = struct {
    value: u64 = unset,
};

const unset = std.math.maxInt(u64);

/// Where plugins and the core add UI: a watcher selector (`#id > N`, see
/// watch.zig) and whether ours go first or last among its children. Element
/// ids are Discord's own names, so these change less often than addresses,
/// but they're still this build's, not the API's.
pub const Slot = struct {
    selector: []const u8 = "",
    /// A slots.Place.
    at: []const u8 = "",
};

/// A table of `name = integer` whose names the schema doesn't fix, such as
/// user setting kinds by their dotted names (quoted in the file). Must have
/// at least one entry.
pub const Names = struct {
    entries: [64]Entry = undefined,
    len: usize = 0,

    pub const Entry = struct { name: []const u8, value: u64 };

    pub fn get(self: *const Names, name: []const u8) ?u64 {
        for (self.entries[0..self.len]) |e| if (std.mem.eql(u8, e.name, name)) return e.value;
        return null;
    }

    fn put(self: *Names, name: []const u8, value: []const u8) void {
        if (self.len == self.entries.len) return;
        const v = std.fmt.parseInt(u64, value, 0) catch return;
        self.entries[self.len] = .{ .name = std.mem.trim(u8, name, "\""), .value = v };
        self.len += 1;
    }
};

pub const Build = struct {
    build: struct {
        version: []const u8 = "",
        /// "yes" on a system we're still porting to: entries may be missing, and
        /// what needs them stays off.
        partial: []const u8 = "no",
    } = .{},
    /// Linux: `EventLoop::dispatch` of calloop, for ui_thread.zig.
    loop: if (builtin.os.tag == .linux) struct { dispatch: Addr = .{} } else struct {} = .{},
    gpui: struct {
        div_layout_closure: Addr = .{},
        div_children_push: Addr = .{},
        div_layout_env_children: Value = .{},
        div_interactivity: Value = .{},
        author_id: Value = .{},
        element_id: Value = .{},
        element_id_numbered: Value = .{},
        window_request_layout: Addr = .{},
        layout_bounds: Addr = .{},
        paint_quad: Addr = .{},
        paint_svg: Addr = .{},
        font: Addr = .{},
        shared_string_new: Addr = .{},
        shape_line: Addr = .{},
        shaped_line_paint: Addr = .{},
        shaped_line_drop: Addr = .{},
        window_text_system: Value = .{},
        accessibility_flag: Value = .{},
        style_template: struct { hex: []const u8 = "" } = .{},
        dispatch_event: Addr = .{},
        window_refresh: Addr = .{},
        app_notify: Addr = .{},
        view_stack: Value = .{},
        insert_hitbox: Addr = .{},
        mouse_hit_test: Value = .{},
        input_mouse_down: Value = .{},
        input_mouse_up: Value = .{},
        input_mouse_move: Value = .{},
        input_key_down: Value = .{},
    } = .{},
    settings: struct {
        sidebar_experience: Addr = .{},
        sidebar_visible: Addr = .{},
        page_label: Addr = .{},
        claimed_page: Value = .{},
        claimed_renderer: Addr = .{},
    } = .{},
    user_settings: struct {
        state_read: Addr = .{},
        guard_drop: Addr = .{},
        settings_field: Value = .{},
        own_user: Value = .{},
        get_bool: Addr = .{},
        set_bool: Addr = .{},
        /// Setting name (as plugins ask for it) to the kind byte.
        kinds: Names = .{},
    } = .{},
    client: struct {
        typed: Addr = .{},
        send: Addr = .{},
        message_text: Value = .{},
        message_flags: Value = .{},
    } = .{},
    links: struct {
        trusted_domain: Addr = .{},
        may_open: Addr = .{},
    } = .{},
    gateway: struct {
        command_json: Addr = .{},
    } = .{},
    badge: struct {
        total: Addr = .{},
        tray_icon: Addr = .{},
    } = .{},
    clipboard: struct {
        read_primary: Addr = .{},
    } = .{},
    sound: struct {
        play: Addr = .{},
    } = .{},
    events: struct {
        dispatch_apply: Addr = .{},
        decode: Addr = .{},
        record_size: Value = .{},
        record_sequence: Value = .{},
        record_name: Value = .{},
        record_json: Value = .{},
    } = .{},
    embeds: struct {
        page_script: Addr = .{},
        page_script_len: Value = .{},
    } = .{},
    slots: struct {
        /// The user panel's button row: mute, deafen, settings.
        user_area: Slot = .{},
        /// Under the version lines at the bottom of the settings sidebar.
        settings_footer: Slot = .{},
        /// Above the member list.
        member_list: Slot = .{},
        /// After a name in the member list.
        member_name: Slot = .{},
        /// After a name in the DM list.
        dm_name: Slot = .{},
        /// The right end of a channel's row in the channel list.
        channel_row: Slot = .{},
        /// The same for text channels.
        text_channel_row: Slot = .{},
        channel: Slot = .{},
        /// Above the server list, under the home button.
        server_list: Slot = .{},
        /// A message in the chat.
        message: Slot = .{},
        /// After the author's name and the time, in the first message of a group.
        message_name: Slot = .{},
        /// Above a message's text, under its author.
        message_text: Slot = .{},
        /// The buttons right of the message box: gift, GIF, stickers.
        composer_buttons: Slot = .{},
        // Parts that can only be hidden.
        /// The gift button by the message box.
        composer_gift: Slot = .{},
        /// "Server Boosts" above the channel list.
        boost_row: Slot = .{},
        /// The arrow next to mute.
        mute_menu: Slot = .{},
        /// The arrow next to deafen.
        deafen_menu: Slot = .{},
        /// Rows above the DM list.
        dm_nitro: Slot = .{},
        dm_shop: Slot = .{},
        dm_quests: Slot = .{},
        /// The quest above the user panel.
        quest_bar: Slot = .{},
        /// Under the channel's name in the panel shown while in voice.
        voice_panel: Slot = .{},
        /// The whole window, over everything in it.
        window: Slot = .{},
    } = .{},

    /// The image base the addresses in a build file are written against.
    pub const link_base: u64 = if (builtin.os.tag == .windows) 0x140000000 else 0;

    /// The first entry of a table ("gpui") that this build doesn't have.
    pub fn missing(b: *const Build, comptime table: []const u8) ?[]const u8 {
        return firstUnset(@FieldType(Build, table), &@field(b, table), table ++ ".");
    }
};

pub const Error = error{ BadLine, MissingEntry };

/// Parse a build file into `Build`. `text` must outlive the result: strings
/// point into it. On `error.MissingEntry`, `missing` names the entry.
pub fn parse(text: []const u8, missing: *[]const u8) Error!Build {
    var b: Build = .{};
    var table: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[') {
            if (line[line.len - 1] != ']') return error.BadLine;
            table = line[1 .. line.len - 1];
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse return error.BadLine;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        set(Build, &b, table, key, value);
    }
    if (!std.mem.eql(u8, b.build.partial, "yes")) if (firstUnset(Build, &b, "")) |name| {
        missing.* = name;
        return error.MissingEntry;
    };
    return b;
}

/// A `#` outside a string starts a comment.
fn stripComment(line: []const u8) []const u8 {
    var in_string = false;
    for (line, 0..) |c, i| {
        if (c == '"') in_string = !in_string;
        if (c == '#' and !in_string) return line[0..i];
    }
    return line;
}

/// Store `key = value` of table `path` (dotted) into the matching field of
/// `T`, if the schema has one. Entries the schema doesn't name are skipped.
fn set(comptime T: type, dest: *T, path: []const u8, key: []const u8, value: []const u8) void {
    const head_end = std.mem.indexOfScalar(u8, path, '.') orelse path.len;
    const head = path[0..head_end];
    const rest = if (head_end < path.len) path[head_end + 1 ..] else "";
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        if (F == Names) {
            if (std.mem.eql(u8, name, head) and rest.len == 0) @field(dest, name).put(key, value);
        } else if (@typeInfo(F) == .@"struct") {
            if (std.mem.eql(u8, name, head)) set(F, &@field(dest, name), rest, key, value);
        } else if (path.len == 0 and std.mem.eql(u8, name, key)) {
            switch (F) {
                u64 => @field(dest, name) = std.fmt.parseInt(u64, value, 0) catch unset,
                []const u8 => @field(dest, name) = std.mem.trim(u8, value, "\""),
                else => @compileError("build schema: unsupported field type " ++ @typeName(F)),
            }
        }
    }
}

/// Dotted name of the first entry the file didn't set, or null.
fn firstUnset(comptime T: type, v: *const T, comptime prefix: []const u8) ?[]const u8 {
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |field, F| {
        const name = prefix ++ field;
        if (F == Names) {
            if (@field(v, field).len == 0) return name;
            continue;
        }
        switch (@typeInfo(F)) {
            .@"struct" => if (firstUnset(F, &@field(v, field), name ++ ".")) |m| return m,
            else => switch (F) {
                u64 => if (@field(v, field) == unset) return name,
                []const u8 => if (@field(v, field).len == 0) return name,
                else => unreachable,
            },
        }
    }
    return null;
}

pub const Known = struct { id: build_id.Identity, build: Build };

/// The build files for this system compiled into the library, parsed at
/// compile time.
pub const known: [build_files.names.len]Known = blk: {
    @setEvalBranchQuota(10_000_000);
    var out: [build_files.names.len]Known = undefined;
    for (build_files.names, 0..) |name, i| {
        const text = @embedFile("build:" ++ name);
        var missing: []const u8 = "";
        const head = build_id.parseBuild(text) orelse @compileError("builds/" ++ name ++ ": [build] doesn't say which exe it's for");
        out[i] = .{ .id = head.id, .build = parse(text, &missing) catch |err| switch (err) {
            error.MissingEntry => @compileError("builds/" ++ name ++ ": missing " ++ missing),
            error.BadLine => @compileError("builds/" ++ name ++ ": a line isn't `[table]` or `key = value`"),
        } };
    }
    break :blk out;
};

test "parse a build file" {
    const text =
        \\[build]
        \\version = "1.2.3" # trailing comment
        \\pe_hash = 0x10
        \\pe_checksum = 0x20
        \\size_of_image = 0x30
        \\[loop.dispatch]
        \\va = 26
        \\[gpui.div_layout_closure]
        \\kind = "fn"
        \\va = 0x140001000
        \\how = "a # in a string is not a comment"
        \\[gpui.div_children_push]
        \\va = 0x140002000
        \\[gpui.div_layout_env_children]
        \\value = 0x280
        \\[gpui.div_interactivity]
        \\value = 0x38
        \\[gpui.author_id]
        \\value = 0xd0
        \\[gpui.element_id]
        \\value = 0x390
        \\[gpui.window_request_layout]
        \\va = 5
        \\[gpui.layout_bounds]
        \\va = 6
        \\[gpui.paint_quad]
        \\va = 7
        \\[gpui.paint_svg]
        \\va = 17
        \\[gpui.font]
        \\va = 18
        \\[gpui.shared_string_new]
        \\va = 22
        \\[gpui.shape_line]
        \\va = 19
        \\[gpui.shaped_line_paint]
        \\va = 20
        \\[gpui.shaped_line_drop]
        \\va = 21
        \\[gpui.window_text_system]
        \\value = 0x37d8
        \\[gpui.accessibility_flag]
        \\value = 0x27b0
        \\[gpui.style_template]
        \\hex = "00ff"
        \\[gpui.dispatch_event]
        \\va = 12
        \\[gpui.app_notify]
        \\va = 24
        \\[gpui.view_stack]
        \\value = 0x2c98
        \\[gpui.window_refresh]
        \\va = 14
        \\[gpui.insert_hitbox]
        \\va = 15
        \\[gpui.mouse_hit_test]
        \\value = 16
        \\[gpui.input_mouse_down]
        \\value = 10
        \\[gpui.input_mouse_up]
        \\value = 11
        \\[gpui.input_mouse_move]
        \\value = 13
        \\[gpui.input_key_down]
        \\value = 7
        \\[gpui.element_id_numbered]
        \\value = 5
        \\[client.send]
        \\va = 25
        \\[client.message_flags]
        \\value = 0x258
        \\[client.message_text]
        \\value = 0xe0
        \\[client.typed]
        \\va = 24
        \\[links.trusted_domain]
        \\va = 32
        \\[links.may_open]
        \\va = 33
        \\[gateway.command_json]
        \\va = 34
        \\[badge.total]
        \\va = 35
        \\[badge.tray_icon]
        \\va = 36
        \\[clipboard.read_primary]
        \\va = 37
        \\[sound.play]
        \\va = 31
        \\[events.decode]
        \\va = 23
        \\[events.dispatch_apply]
        \\va = 30
        \\[events.record_size]
        \\value = 0xb0
        \\[events.record_sequence]
        \\value = 8
        \\[events.record_name]
        \\value = 0x10
        \\[events.record_json]
        \\value = 0x38
        \\[slots.member_list]
        \\selector = "#a"
        \\at = "first"
        \\[slots.member_name]
        \\selector = "#a"
        \\at = "last"
        \\[slots.dm_name]
        \\selector = "#a"
        \\at = "last"
        \\[slots.channel]
        \\selector = "#sidebar-channel"
        \\at = "last"
        \\[slots.text_channel_row]
        \\selector = "#a-*"
        \\at = "first"
        \\[slots.channel_row]
        \\selector = "#a"
        \\at = "last"
        \\[slots.server_list]
        \\selector = "#a"
        \\at = "first"
        \\[slots.message]
        \\selector = "#a-*"
        \\at = "last"
        \\[slots.message_name]
        \\selector = "#m > 0"
        \\at = "last"
        \\[slots.message_text]
        \\selector = "#a-*"
        \\at = "first"
        \\[embeds.page_script]
        \\va = 0x140001000
        \\[embeds.page_script_len]
        \\value = 9
        \\[slots.composer_gift]
        \\selector = "#composer_gift"
        \\at = "itself"
        \\[slots.boost_row]
        \\selector = "#boost_row"
        \\at = "itself"
        \\[slots.mute_menu]
        \\selector = "#mute_menu"
        \\at = "itself"
        \\[slots.deafen_menu]
        \\selector = "#deafen_menu"
        \\at = "itself"
        \\[slots.dm_nitro]
        \\selector = "#dm_nitro"
        \\at = "itself"
        \\[slots.dm_shop]
        \\selector = "#dm_shop"
        \\at = "itself"
        \\[slots.dm_quests]
        \\selector = "#dm_quests"
        \\at = "itself"
        \\[slots.quest_bar]
        \\selector = "#quest_bar"
        \\at = "itself"
        \\[slots.composer_buttons]
        \\selector = "#a > 0"
        \\at = "first"
        \\[slots.voice_panel]
        \\selector = "#a"
        \\at = "last"
        \\[slots.window]
        \\selector = "#a"
        \\at = "last"
        \\[settings.sidebar_experience]
        \\va = 8
        \\[settings.sidebar_visible]
        \\va = 9
        \\[settings.page_label]
        \\va = 10
        \\[settings.claimed_page]
        \\value = 13
        \\[settings.claimed_renderer]
        \\va = 11
        \\[user_settings.state_read]
        \\va = 20
        \\[user_settings.guard_drop]
        \\va = 21
        \\[user_settings.settings_field]
        \\value = 0x2b0
        \\[user_settings.own_user]
        \\value = 0x2610
        \\[user_settings.get_bool]
        \\va = 22
        \\[user_settings.set_bool]
        \\va = 23
        \\[user_settings.kinds]
        \\"status.show_current_game" = 22
        \\"a.b" = 0x10
        \\[slots.user_area]
        \\selector = "#account-row > #el"
        \\at = "first"
        \\[slots.settings_footer]
        \\selector = "#settings-footer-version > 0"
        \\at = "last"
        \\[not.in.schema]
        \\va = 4
    ;
    var missing: []const u8 = "";
    const b = try parse(text, &missing);
    try std.testing.expectEqualStrings("1.2.3", b.build.version);
    try std.testing.expectEqual(@as(u64, 0x140001000), b.gpui.div_layout_closure.va);
    try std.testing.expectEqual(@as(u64, 0x390), b.gpui.element_id.value);
    try std.testing.expectEqual(@as(?u64, 22), b.user_settings.kinds.get("status.show_current_game"));
    try std.testing.expectEqual(@as(?u64, 0x10), b.user_settings.kinds.get("a.b"));
    try std.testing.expectEqualStrings("#account-row > #el", b.slots.user_area.selector);

    const short = text[0..comptime std.mem.indexOf(u8, text, "[user_settings.state_read").?];
    try std.testing.expectError(error.MissingEntry, parse(short, &missing));
    try std.testing.expectEqualStrings("user_settings.state_read.va", missing);

    const partial = try parse(short ++ "[build]\npartial = \"yes\"\n", &missing);
    try std.testing.expectEqualStrings("user_settings.state_read.va", partial.missing("user_settings").?);
    try std.testing.expectEqual(null, partial.missing("client"));
    try std.testing.expect(partial.client.typed.known() and !partial.user_settings.get_bool.known());
}

test "the shipped build files parse" {
    try std.testing.expect(known.len > 0);
}
