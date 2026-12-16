//! The Woycord settings page: claims a page that exists but stays hidden
//! (docs/settings.md, "The enum problem, and the plan"), shows it in the
//! sidebar after Phoenix, names it, and draws its body with our own element.
//!
//! - Placement: the Experience section's page slice is pointed at a copy with
//!   the claimed page last. A data patch.
//! - Visibility: the per-page check returns true for the claimed page.
//! - Label: the page -> label function returns "Woycord" for it.
//! - Body: the claimed page's renderer is replaced; it hands back our panel.

const std = @import("std");
const builds = @import("../builds.zig");
const hook = @import("../hook.zig");
const log = @import("../log.zig");
const mem = @import("../mem.zig");
const rust = @import("../rust.zig");
const thread = @import("../thread.zig");
const element = @import("element.zig");
const panel = @import("panel.zig");

extern "kernel32" fn VirtualProtect(addr: *anyopaque, size: usize, new: u32, old: *u32) callconv(.winapi) std.os.windows.BOOL;
const PAGE_READWRITE = 0x04;

const Ui = thread.Ui;

var claimed: u8 = 0;
var pages: [64]u8 = undefined;
/// Experience's page slice, and what it was before.
var slice_at: usize = 0;
var slice_was: [2]usize = undefined;
var label_original: *const fn (out: *rust.SharedString, page: u8) callconv(.c) *rust.SharedString = undefined;
const label_text = "Woycord";

pub fn init(b: *const builds.Build, at: *const fn (u64) usize) !void {
    claimed = @intCast(b.settings.claimed_page.value);

    // Experience's &[Page] is at +0x30 of its section entry, in .rdata.
    const slice: *[2]usize = @ptrFromInt(at(b.settings.sidebar_experience.va) + 0x30);
    if (slice[1] == 0 or slice[1] >= pages.len or !mem.readable(slice[0], slice[1])) return error.UnexpectedSection;
    const old: []const u8 = @as([*]const u8, @ptrFromInt(slice[0]))[0..slice[1]];
    for (old) |p| if (p >= pages.len) return error.UnexpectedSection;
    var n: usize = 0;
    for (old) |p| if (p != claimed) {
        pages[n] = p;
        n += 1;
    };
    pages[n] = claimed;
    n += 1;

    try hook.attach(at(b.settings.sidebar_visible.va), Visible);
    label_original = @ptrFromInt(try hook.replace(at(b.settings.page_label.va), &label));
    _ = try hook.replace(at(b.settings.claimed_renderer.va), &render);

    slice_was = slice.*;
    if (!writeSlice(slice, .{ @intFromPtr(&pages), n })) return error.ProtectFailed;
    slice_at = @intFromPtr(slice);
    log.info("settings: page {d} claimed, shown after {d} pages of Experience", .{ claimed, n - 1 });
}

fn writeSlice(slice: *[2]usize, value: [2]usize) bool {
    var prot: u32 = 0;
    if (VirtualProtect(slice, 16, PAGE_READWRITE, &prot) == .FALSE) return false;
    slice.* = value;
    _ = VirtualProtect(slice, 16, prot, &prot);
    return true;
}

/// Put Discord's own page list back. The hooks go with hook.detachAll.
pub fn undo() void {
    if (slice_at != 0) _ = writeSlice(@ptrFromInt(slice_at), slice_was);
    slice_at = 0;
}

/// `visible(env, &page) -> bool`, once per page while the sidebar is built.
const Visible = struct {
    pub const thread: hook.Thread = .ui;
    var page: u8 = 0xff;

    pub fn enter(_: Ui, c: hook.Context) void {
        page = @as(*const u8, @ptrFromInt(c.arg(1))).*;
    }
    pub fn leave(_: Ui, c: hook.Context) void {
        if (page == claimed) c.setReturn(1);
    }
};

fn label(out: *rust.SharedString, page: u8) callconv(.c) *rust.SharedString {
    if (page != claimed) return label_original(out, page);
    out.* = rust.SharedString.static(label_text);
    return out;
}

var rendered = false;

/// The page body: `fn(out *AnyElement, ...)`, like every page renderer.
fn render(out: *element.AnyElement, _: usize, _: usize, _: usize) callconv(.c) *element.AnyElement {
    out.* = element.any(panel.Panel, &panel.panel);
    if (!rendered) {
        rendered = true;
        log.info("settings: drawing the Woycord page", .{});
    }
    return out;
}
