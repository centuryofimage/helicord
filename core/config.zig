//! Saved settings: settings.json beside helicord.dll, shaped like Vencord's,
//!
//!     { "updates": "notify", "plugins": { "MemberCount": { "enabled": true, "voiceActivity": false } } }
//!
//! so each plugin's options sit next to its `enabled`. The parsed tree is
//! kept, and entries of plugins that aren't loaded are written back as they were.
//!
//! `set` writes the whole tree back, so reading and writing are for one thread.

const std = @import("std");
const files = @import("files.zig");
const log = @import("log.zig");
const thread = @import("thread.zig");
const json = std.json;

const file_name = "settings.json";

/// Never freed: the tree lives as long as Discord, and a change leaks only
/// the old value's few bytes.
var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
var root: json.Value = .{ .object = .empty };
/// The file was there but unreadable: don't overwrite what the user has.
var read_only = false;

pub fn load() void {
    const text = files.read(arena.allocator(), file_name, 1 << 20) orelse {
        if (files.exists(file_name)) {
            read_only = true;
            log.info("config: can't read {s}; changes won't be saved", .{file_name});
        }
        return;
    };
    parse(text) catch |err| {
        read_only = true;
        log.info("config: {s} doesn't parse ({t}); using defaults, changes won't be saved", .{ file_name, err });
    };
}

fn parse(text: []const u8) !void {
    const v = try json.parseFromSliceLeaky(json.Value, arena.allocator(), text, .{});
    if (v != .object) return error.NotAnObject;
    root = v;
}

pub fn get(_: thread.Ui, plugin: []const u8, key: []const u8) ?json.Value {
    const plugins = root.object.get("plugins") orelse return null;
    if (plugins != .object) return null;
    const p = plugins.object.get(plugin) orelse return null;
    if (p != .object) return null;
    return p.object.get(key);
}

pub fn getBool(on_ui: thread.Ui, plugin: []const u8, key: []const u8) ?bool {
    const v = get(on_ui, plugin, key) orelse return null;
    return if (v == .bool) v.bool else null;
}

pub fn getInt(on_ui: thread.Ui, plugin: []const u8, key: []const u8) ?i64 {
    const v = get(on_ui, plugin, key) orelse return null;
    return if (v == .integer) v.integer else null;
}

pub fn getString(on_ui: thread.Ui, plugin: []const u8, key: []const u8) ?[]const u8 {
    const v = get(on_ui, plugin, key) orelse return null;
    return if (v == .string) v.string else null;
}

/// One of Helicord's own settings. `updates` is also read by the launcher.
pub fn getOwn(_: thread.Ui, key: []const u8) ?[]const u8 {
    const v = root.object.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

pub fn setOwn(_: thread.Ui, comptime key: []const u8, value: []const u8) void {
    const a = arena.allocator();
    const copy = a.dupe(u8, value) catch return;
    root.object.put(a, key, .{ .string = copy }) catch return;
    save();
}

/// Set and save. Strings are copied.
pub fn set(_: thread.Ui, plugin: []const u8, key: []const u8, value: json.Value) void {
    put(plugin, key, value) catch {
        log.info("config: out of memory, {s}.{s} not saved", .{ plugin, key });
        return;
    };
    save();
}

fn put(plugin: []const u8, key: []const u8, value: json.Value) !void {
    const a = arena.allocator();
    const plugins = try child(&root, "plugins");
    const p = try child(plugins, plugin);
    const v: json.Value = if (value == .string) .{ .string = try a.dupe(u8, value.string) } else value;
    if (p.object.getPtr(key)) |old| old.* = v else try p.object.put(a, try a.dupe(u8, key), v);
}

/// The object under `key`, made (or made an object) if needed.
fn child(v: *json.Value, key: []const u8) !*json.Value {
    const a = arena.allocator();
    if (v.object.getPtr(key)) |p| {
        if (p.* != .object) p.* = .{ .object = .empty };
        return p;
    }
    try v.object.put(a, try a.dupe(u8, key), .{ .object = .empty });
    return v.object.getPtr(key).?;
}

fn save() void {
    if (read_only) return;
    const text = json.Stringify.valueAlloc(std.heap.smp_allocator, root, .{ .whitespace = .indent_2 }) catch return;
    defer std.heap.smp_allocator.free(text);
    if (!files.write(file_name, text)) log.info("config: could not write {s}", .{file_name});
}

test "set and read back, keeping unknown plugins" {
    defer root = .{ .object = .empty };
    const on_ui = thread.forTest();
    try parse("{\"plugins\":{\"Gone\":{\"enabled\":true,\"x\":[1,2]}}}");
    try put("MemberCount", "enabled", .{ .bool = true });
    try put("MemberCount", "mode", .{ .integer = 2 });
    try put("MemberCount", "mode", .{ .integer = 3 });
    try put("TextReplace", "rule", .{ .string = "a\"b" });
    const text = try json.Stringify.valueAlloc(std.testing.allocator, root, .{});
    defer std.testing.allocator.free(text);
    try parse(text);
    try std.testing.expectEqual(true, getBool(on_ui, "MemberCount", "enabled").?);
    try std.testing.expectEqual(3, getInt(on_ui, "MemberCount", "mode").?);
    try std.testing.expectEqualStrings("a\"b", getString(on_ui, "TextReplace", "rule").?);
    try std.testing.expectEqual(2, get(on_ui, "Gone", "x").?.array.items.len);
    try std.testing.expectEqual(null, getBool(on_ui, "MemberCount", "mode"));
}
