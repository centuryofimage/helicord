//! os.zig for Windows.

const std = @import("std");
const os = @import("os.zig");

const L = std.unicode.utf8ToUtf16LeStringLiteral;
const Str = ?[*:0]const u16;
const HWND = ?*anyopaque;

extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "user32" fn MessageBoxW(parent: HWND, text: Str, title: Str, flags: u32) callconv(.winapi) c_int;
extern "user32" fn SetWindowPos(window: HWND, after: isize, x: c_int, y: c_int, w: c_int, h: c_int, flags: u32) callconv(.winapi) std.os.windows.BOOL;

/// commctrl.h declares these two with 1-byte packing.
const Button = extern struct { id: c_int align(1), text: Str align(1) };
const TaskDialogConfig = extern struct {
    size: u32 align(1) = @sizeOf(TaskDialogConfig),
    parent: HWND align(1) = null,
    instance: ?*anyopaque align(1) = null,
    flags: u32 align(1) = 0,
    common_buttons: u32 align(1) = 0,
    title: Str align(1) = null,
    icon: usize align(1) = 0,
    heading: Str align(1) = null,
    text: Str align(1) = null,
    button_count: u32 align(1) = 0,
    buttons: ?[*]const Button align(1) = null,
    default_button: c_int align(1) = 0,
    radio_count: u32 align(1) = 0,
    radios: ?[*]const Button align(1) = null,
    default_radio: c_int align(1) = 0,
    checkbox: Str align(1) = null,
    details: Str align(1) = null,
    details_open: Str align(1) = null,
    details_closed: Str align(1) = null,
    footer_icon: usize align(1) = 0,
    footer: Str align(1) = null,
    callback: ?*const fn (HWND, u32, usize, isize, isize) callconv(.winapi) i32 align(1) = null,
    callback_data: isize align(1) = 0,
    width: u32 align(1) = 0,
};
const TaskDialogIndirect = *const fn (config: *const TaskDialogConfig, button: *c_int, radio: ?*c_int, checked: ?*c_int) callconv(.winapi) i32;

const LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x800;
const TDF_ALLOW_DIALOG_CANCELLATION = 0x8;
const TDCBF_OK_BUTTON = 0x1;
const TD_INFORMATION_ICON = 0xfffd;
const TDN_CREATED = 0;
const MB_ICONINFORMATION = 0x40;
const MB_TOPMOST = 0x40000;
const IDOK = 1;
const other_id = 100;

pub fn ask(_: std.Io, gpa: std.mem.Allocator, m: os.Message) !os.Answer {
    const title = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.title);
    defer gpa.free(title);
    const heading = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.heading);
    defer gpa.free(heading);
    const text = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.text);
    defer gpa.free(text);
    const other = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, m.other);
    defer gpa.free(other);

    if (taskDialog()) |show| {
        const buttons = [_]Button{.{ .id = other_id, .text = other }};
        var pressed: c_int = 0;
        if (show(&.{
            .flags = TDF_ALLOW_DIALOG_CANCELLATION,
            .common_buttons = TDCBF_OK_BUTTON,
            .title = title,
            .icon = TD_INFORMATION_ICON,
            .heading = heading,
            .text = text,
            .button_count = buttons.len,
            .buttons = &buttons,
            .default_button = IDOK,
            .callback = &toFront,
        }, &pressed, null, null) >= 0) return if (pressed == other_id) .other else .ok;
    }
    const both = try std.mem.concatWithSentinel(gpa, u16, &.{ heading, L("\n\n"), text }, 0);
    defer gpa.free(both);
    return if (MessageBoxW(null, both, title, MB_ICONINFORMATION | MB_TOPMOST) == 0) error.NoMessageBox else .ok;
}

/// Only in version 6 of comctl32, which a program gets by asking for it in its
/// manifest (os/windows.manifest). Looked up here and not linked, because an
/// exe that links it doesn't start at all without the manifest.
fn taskDialog() ?TaskDialogIndirect {
    const lib = LoadLibraryExW(L("comctl32.dll"), null, LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return null;
    return @ptrCast(GetProcAddress(lib, "TaskDialogIndirect") orelse return null);
}

/// Above the window of whatever we just started.
fn toFront(window: HWND, event: u32, _: usize, _: isize, _: isize) callconv(.winapi) i32 {
    const topmost = -1;
    const keep_place_and_size = 0x1 | 0x2;
    if (event == TDN_CREATED) _ = SetWindowPos(window, topmost, 0, 0, 0, 0, keep_place_and_size);
    return 0;
}

test "TASKDIALOGCONFIG as commctrl.h lays it out" {
    try std.testing.expectEqual(160, @sizeOf(TaskDialogConfig));
    try std.testing.expectEqual(12, @sizeOf(Button));
}
