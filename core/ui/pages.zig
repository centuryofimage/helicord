//! What the Helicord page shows: the plugin list with search and filters, a
//! page per plugin with its options, and the client's own page. Laid out like
//! Vencord's plugin settings.

const std = @import("std");
const h = @import("helicord_h");
const text = @import("text.zig");
const ui = @import("mu.zig");
const w = @import("widgets.zig");
const plugins = @import("../plugins.zig");
const actions = @import("../actions.zig");
const updates = @import("../updates.zig");
const log = @import("../log.zig");
const thread = @import("../thread.zig");
const mu = ui.mu;
const colors = w.colors;
const Ctx = *mu.mu_Context;
const Plugin = plugins.Plugin;
const Ui = thread.Ui;

pub var client_version: []const u8 = "?";
pub var discord_build: []const u8 = "?";

const Tab = enum { plugins, updates, about };
const Filter = enum { all, enabled, disabled };

var tab: Tab = .plugins;
var filter: Filter = .all;
/// The plugin whose own page is open.
var open: ?usize = null;
var search: w.Field = .{};
/// Text fields of the open plugin's string options, by option.
var fields: [16]w.Field = @splat(.{});

pub fn build(on_ui: Ui, c: Ctx) void {
    if (open) |i| return plugin(on_ui, c, i);
    const r = w.row(c, 32);
    ui.text(c, "Helicord", &text.title, r.x, r.y + 3, colors.text_);
    const labels = [_][]const u8{ "Plugins", "Updates", "About" };
    var widths: c_int = 8 * (labels.len - 1);
    for (labels) |l| widths += w.buttonWidth(l);
    if (w.segments(c, "tab", r.x + r.w - widths, r.y, &labels, @backingInt(tab))) |t| tab = @fromBackingInt(@intCast(t));
    w.space(c, 12);
    switch (tab) {
        .plugins => pluginList(on_ui, c),
        .updates => updatePage(on_ui, c),
        .about => about(c),
    }
}

/// Typing changed the focused field; save it if it's an option.
pub fn edited(on_ui: Ui) void {
    const i = open orelse return;
    const p = plugins.all()[i];
    for (0..@min(p.optionCount(), fields.len)) |k| {
        const o = p.options[k];
        if (o.kind != h.HELI_OPTION_STRING) continue;
        if (!std.mem.eql(u8, p.string(on_ui, o), fields[k].value())) p.setOption(on_ui, o, .{ .string = fields[k].value() });
    }
}

fn show(on_ui: Ui, i: usize) void {
    open = i;
    w.focused = null;
    const p = plugins.all()[i];
    for (0..@min(p.optionCount(), fields.len)) |k| {
        if (p.options[k].kind == h.HELI_OPTION_STRING) fields[k].set(p.string(on_ui, p.options[k]));
    }
}

// ---- The list ------------------------------------------------------------

const gap = 12;
const card_h = 104;

fn pluginList(on_ui: Ui, c: Ctx) void {
    const r = w.row(c, 40);
    w.field(c, &search, r, "Search for a plugin...");
    ui.svg(c, .{ .x = r.x + r.w - 32, .y = r.y + 10, .w = 20, .h = 20 }, w.icons.search, colors.faint);

    const f = w.row(c, 32);
    const names = [_][]const u8{ "All", "Enabled", "Disabled" };
    if (w.segments(c, "filter", f.x, f.y, &names, @backingInt(filter))) |n| filter = @fromBackingInt(@intCast(n));

    // By name, whatever order they started in.
    var order: [128]usize = undefined;
    var n: usize = 0;
    var on: usize = 0;
    for (plugins.all(), 0..) |p, i| {
        on += @intFromBool(p.on);
        if (!matches(p, search.value())) continue;
        order[n] = i;
        n += 1;
    }
    std.mem.sort(usize, order[0..n], {}, struct {
        fn lt(_: void, a: usize, b: usize) bool {
            return std.ascii.lessThanIgnoreCase(plugins.all()[a].name, plugins.all()[b].name);
        }
    }.lt);

    var buf: [64]u8 = undefined;
    const tally = std.fmt.bufPrint(&buf, "{d} of {d} on", .{ on, plugins.all().len }) catch "";
    ui.text(c, tally, &text.body, f.x + f.w - @as(c_int, @intFromFloat(@ceil(text.body.width(tally)))), f.y + 7, colors.faint);
    w.space(c, 4);

    if (n == 0) return w.line(c, "No plugins meet the search criteria.", &text.body, colors.muted);
    var k: usize = 0;
    while (k < n) : (k += 2) {
        const both = w.row(c, card_h + gap - c.style.*.spacing);
        const cw = @divTrunc(both.w - gap, 2);
        card(on_ui, c, order[k], .{ .x = both.x, .y = both.y, .w = cw, .h = card_h });
        if (k + 1 < n) card(on_ui, c, order[k + 1], .{ .x = both.x + cw + gap, .y = both.y, .w = cw, .h = card_h });
    }
}

fn matches(p: Plugin, query: []const u8) bool {
    switch (filter) {
        .all => {},
        .enabled => if (!p.on) return false,
        .disabled => if (p.on) return false,
    }
    const q = std.mem.trim(u8, query, " ");
    if (q.len == 0 or has(p.name, q) or has(p.description, q)) return true;
    // "gat" finds GameActivityToggle.
    var capitals: [16]u8 = undefined;
    var n: usize = 0;
    for (p.name) |ch| if (std.ascii.isUpper(ch) and n < capitals.len) {
        capitals[n] = ch;
        n += 1;
    };
    if (has(capitals[0..n], q)) return true;
    if (p.tags != null) {
        var i: usize = 0;
        while (p.tags[i]) |t| : (i += 1) if (has(std.mem.span(t), q)) return true;
    }
    return false;
}

fn has(s: []const u8, q: []const u8) bool {
    return std.ascii.findIgnoreCase(s, q) != null;
}

fn card(on_ui: Ui, c: Ctx, i: usize, r: w.Rect) void {
    const p = &plugins.all()[i];
    const press = w.area(c, "card", i, r);
    ui.roundRect(c, r, if (press.hover) colors.card_hover else colors.card, 8);

    const clicked = w.toggle(c, "on", i, r.x + r.w - 52, r.y + 12, p.on, !p.failed);
    const icon: w.Rect = .{ .x = r.x + r.w - 82, .y = r.y + 14, .w = 20, .h = 20 };
    ui.svg(c, icon, if (p.optionCount() > 0) w.icons.gear else w.icons.info, if (press.hover) colors.text_ else colors.faint);

    _ = w.wrapped(c, p.name, &text.strong, r.x + 14, r.y + 15, r.w - 110, 1, if (p.failed) colors.red else colors.text_);
    _ = w.wrapped(c, p.description, &text.body, r.x + 14, r.y + 42, r.w - 28, 3, colors.muted);

    if (clicked) {
        switchPlugin(on_ui, p);
    } else if (press.clicked) {
        show(on_ui, i);
    }
}

fn switchPlugin(on_ui: Ui, p: *Plugin) void {
    p.set(on_ui, !p.on);
    log.info("panel: {s} {s}", .{ p.name, if (p.on) "on" else "off" });
}

// ---- One plugin ----------------------------------------------------------

fn plugin(on_ui: Ui, c: Ctx, i: usize) void {
    const p = &plugins.all()[i];
    const top = w.row(c, 32);
    const back: w.Rect = .{ .x = top.x, .y = top.y, .w = 32, .h = 32 };
    const press = w.area(c, "back", 0, back);
    ui.roundRect(c, back, if (press.hover) colors.card_hover else colors.card, 8);
    ui.svg(c, .{ .x = back.x + 6, .y = back.y + 6, .w = 20, .h = 20 }, w.icons.back, colors.text_);
    if (press.clicked) {
        open = null;
        w.focused = null;
    }
    _ = w.wrapped(c, p.name, &text.title, top.x + 44, top.y + 3, top.w - 110, 1, colors.text_);
    if (w.toggle(c, "on", i, top.x + top.w - 40, top.y + 4, p.on, !p.failed)) switchPlugin(on_ui, p);
    w.space(c, 8);

    paragraph(c, p.description, colors.muted);
    if (p.failed) paragraph(c, "This plugin couldn't start on this Discord build. The log says why.", colors.red);
    tagRow(c, p);

    if (p.authors.len > 0) {
        heading(c, "Authors");
        paragraph(c, p.authors, colors.muted);
    }
    heading(c, "Settings");
    const n = @min(p.optionCount(), fields.len);
    if (n == 0) return paragraph(c, "There are no settings for this plugin.", colors.muted);
    for (0..n) |k| option(on_ui, c, p, k);
}

fn heading(c: Ctx, s: []const u8) void {
    w.space(c, 12);
    w.line(c, s, &text.strong, colors.text_);
}

fn paragraph(c: Ctx, s: []const u8, color: w.Color) void {
    // The width is known before the row is, which needs the height.
    const width = @import("panel.zig").width;
    const lines = w.wrapped(null, s, &text.body, 0, 0, width, 12, color);
    const r = w.row(c, @as(c_int, @intCast(lines)) * text.body.lineHeight());
    _ = w.wrapped(c, s, &text.body, r.x, r.y, width, 12, color);
}

fn tagRow(c: Ctx, p: *const Plugin) void {
    if (p.tags == null or p.tags[0] == null) return;
    const r = w.row(c, 24);
    var x = r.x;
    var i: usize = 0;
    while (p.tags[i]) |t| : (i += 1) {
        const s = std.mem.span(t);
        const tw = @as(c_int, @intFromFloat(@ceil(text.body.width(s)))) + 16;
        if (x + tw > r.x + r.w) break;
        ui.roundRect(c, .{ .x = x, .y = r.y, .w = tw, .h = 24 }, colors.card, 12);
        ui.text(c, s, &text.body, x + 8, r.y + 3, colors.muted);
        x += tw + 6;
    }
}

fn option(on_ui: Ui, c: Ctx, p: *const Plugin, k: usize) void {
    const o = p.options[k];
    const key = std.mem.span(o.key);
    const about_it = if (o.description) |d| std.mem.span(d) else key;
    if (o.kind == h.HELI_OPTION_BOOL) {
        const r = w.row(c, 32);
        const on = p.int(on_ui, o) != 0;
        _ = w.wrapped(c, about_it, &text.body, r.x, r.y + 7, r.w - 60, 1, colors.text_);
        if (w.toggle(c, key, k, r.x + r.w - 40, r.y + 4, on, true)) p.setOption(on_ui, o, .{ .bool = !on });
        return;
    }
    w.space(c, 4);
    paragraph(c, about_it, colors.text_);
    switch (o.kind) {
        h.HELI_OPTION_INT => if (w.slider(c, key, p.int(on_ui, o), o.min, o.max)) |v| p.setOption(on_ui, o, .{ .integer = v }),
        h.HELI_OPTION_SELECT => for (0..plugins.choiceCount(o)) |i| {
            if (w.radio(c, key, i, std.mem.span(o.choices[i]), p.int(on_ui, o) == i)) p.setOption(on_ui, o, .{ .integer = @intCast(i) });
        },
        h.HELI_OPTION_STRING => w.field(c, &fields[k], w.row(c, 40), ""),
        else => {},
    }
}

// ---- Updates -------------------------------------------------------------

fn updatePage(on_ui: Ui, c: Ctx) void {
    var buf: [128]u8 = undefined;
    const v = updates.version();
    const status: []const u8 = switch (updates.state) {
        .unknown => std.fmt.bufPrint(&buf, "Helicord {s}", .{client_version}) catch "",
        .checking => "Looking for a new version...",
        .current => std.fmt.bufPrint(&buf, "Helicord {s} is the newest version.", .{client_version}) catch "",
        .available => std.fmt.bufPrint(&buf, "Helicord {s} is available. This is {s}.", .{ v, client_version }) catch "",
        .installing => "Downloading and installing...",
        .installed => std.fmt.bufPrint(&buf, "Helicord {s} is installed. It loads when Discord restarts.", .{v}) catch "",
        .failed => updates.message(),
    };
    paragraph(c, status, if (updates.state == .failed) colors.red else colors.text_);
    w.space(c, 8);
    const r = w.row(c, 34);
    const label: []const u8 = switch (updates.state) {
        .available => "Download and install",
        .installed => "Restart Discord",
        else => "Check for updates",
    };
    if (!updates.busy() and w.button(c, label, .{ .x = r.x, .y = r.y, .w = w.buttonWidth(label), .h = 34 })) switch (updates.state) {
        .available => updates.install(on_ui),
        .installed => actions.restart(),
        else => updates.check(on_ui),
    };

    heading(c, "Automatic updates");
    const choices = [_]struct { updates.Mode, []const u8 }{
        .{ .auto, "Install new versions by itself, and say when one is ready" },
        .{ .notify, "Only say when there's a new version" },
        .{ .off, "Never look for one by itself" },
    };
    for (choices, 0..) |choice, i| {
        if (w.radio(c, "updates", i, choice[1], updates.mode(on_ui) == choice[0])) updates.setMode(on_ui, choice[0]);
    }
    paragraph(c, "Looks on GitHub shortly after Discord starts and every six hours. GitHub sees your IP address and the installed Helicord version.", colors.muted);
}

// ---- About ---------------------------------------------------------------

fn about(c: Ctx) void {
    var buf: [128]u8 = undefined;
    paragraph(c, std.fmt.bufPrint(&buf, "Version {s} on Discord {s}", .{ client_version, discord_build }) catch "", colors.muted);
    w.space(c, 8);
    const labels = [_][]const u8{ "Restart Discord", "Open log", "Open plugins folder" };
    const r = w.row(c, 34);
    var x = r.x;
    for (labels, 0..) |l, i| {
        const b: w.Rect = .{ .x = x, .y = r.y, .w = w.buttonWidth(l), .h = 34 };
        x += b.w + 8;
        if (!w.button(c, l, b)) continue;
        log.info("panel: clicked {s}", .{l});
        switch (i) {
            0 => actions.restart(),
            1 => actions.openLog(),
            else => actions.openPlugins(),
        }
    }
    heading(c, "Credits");
    paragraph(c, "Plugins are ported from Vencord and Equicord, with their authors listed on each plugin's page. Helicord is free software under GPL-3.0-or-later.", colors.muted);
}

/// For the preview tool and tests.
pub fn showForPreview(on_ui: Ui, which: []const u8) void {
    open = null;
    tab = .plugins;
    if (std.mem.eql(u8, which, "about")) {
        tab = .about;
        return;
    }
    if (std.mem.eql(u8, which, "updates")) {
        tab = .updates;
        return;
    }
    for (plugins.all(), 0..) |p, i| if (std.mem.eql(u8, p.name, which)) show(on_ui, i);
}

test "search matches names, initials and tags" {
    const tags = [_][*c]const u8{ "Activity", null };
    const p: Plugin = .{ .name = "GameActivityToggle", .description = "A button next to mute.", .first = 0, .tags = &tags };
    filter = .all;
    try std.testing.expect(matches(p, "activitytog"));
    try std.testing.expect(matches(p, "GAT"));
    try std.testing.expect(matches(p, " activity "));
    try std.testing.expect(!matches(p, "member"));
    filter = .disabled;
    defer filter = .all;
    try std.testing.expect(!matches(p, "game"));
}
