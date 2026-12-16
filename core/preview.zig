//! Draws the Helicord page to an HTML file, without Discord: `zig build
//! preview -- <out.html> [about | updates | <plugin name>]`. For looking at layout and
//! for screenshots; text is in Segoe UI, close to gg sans in width.
//!
//! It runs the same microui frames the core does and turns their commands
//! into absolutely positioned boxes instead of GPUI quads.

const std = @import("std");
const builds = @import("builds.zig");
const slots = @import("slots.zig");
const thread = @import("thread.zig");
const plugins = @import("plugins.zig");
const ui = @import("ui/mu.zig");
const panel = @import("ui/panel.zig");
const pages = @import("ui/pages.zig");
const text = @import("ui/text.zig");

extern "gdi32" fn CreateCompatibleDC(dc: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn CreateFontW(h: c_int, w: c_int, e: c_int, o: c_int, weight: c_int, i: u32, u: u32, s: u32, cs: u32, op: u32, cp: u32, q: u32, pf: u32, face: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn SelectObject(dc: ?*anyopaque, o: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteObject(o: ?*anyopaque) callconv(.winapi) c_int;
extern "gdi32" fn GetTextExtentPoint32W(dc: ?*anyopaque, s: [*]const u16, n: c_int, out: *[2]c_int) callconv(.winapi) c_int;

var dc: ?*anyopaque = null;

fn width(f: *const text.Face, s: []const u8) f32 {
    var wide: [512]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wide, s) catch return 0;
    // Measured at 10x for sub-pixel widths.
    const gdi = CreateFontW(-@as(c_int, @intFromFloat(f.size * 10)), 0, 0, 0, @intFromFloat(f.weight), 0, 0, 0, 1, 0, 0, 0, 0, std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"));
    const old = SelectObject(dc, gdi);
    defer {
        _ = SelectObject(dc, old);
        _ = DeleteObject(gdi);
    }
    var out: [2]c_int = .{ 0, 0 };
    _ = GetTextExtentPoint32W(dc, &wide, @intCast(n), &out);
    return @as(f32, @floatFromInt(out[0])) / 10;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 2) return error.MissingOutputPath;

    dc = CreateCompatibleDC(null);
    text.measure_instead = &width;
    slots.init(&builds.known[0].build);
    pages.client_version = "preview";
    pages.discord_build = builds.known[0].build.build.version;
    const on_ui = thread.starting();
    plugins.startAll(on_ui);
    pages.showForPreview(on_ui, if (args.len > 2) args[2] else "");
    const size = panel.panel.size();

    var out: std.Io.Writer.Allocating = .init(gpa);
    const w = &out.writer;
    try w.print(
        \\<!doctype html><meta charset=utf-8><style>
        \\body{{margin:20px;background:#313338;width:{d}px;height:{d}px;position:relative;font-family:'Segoe UI'}}
        \\body>*{{position:absolute;white-space:pre}}</style>
        \\
    , .{ size[0], size[1] });
    try ui.writeHtml(w);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[1], .data = out.written() });
}
