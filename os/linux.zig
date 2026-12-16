//! os.zig for Linux. No toolkit is on every system, so the dialogs come from
//! the desktop's own helper programs: zenity (GNOME, Xfce) or kdialog (KDE).

const std = @import("std");
const os = @import("os.zig");

pub fn ask(io: std.Io, gpa: std.mem.Allocator, m: os.Message) !os.Answer {
    const both = try std.fmt.allocPrint(gpa, "{s}\n\n{s}", .{ m.heading, m.text });
    defer gpa.free(both);
    // An extra button prints its label. Escape and closing the window don't.
    if (std.process.run(gpa, io, .{ .argv = &.{ "zenity", "--info", "--no-markup", "--title", m.title, "--text", both, "--ok-label", "OK", "--extra-button", m.other } })) |r| {
        defer gpa.free(r.stdout);
        defer gpa.free(r.stderr);
        if (std.mem.eql(u8, std.mem.trim(u8, r.stdout, "\n"), m.other)) return .other;
        // 0 is OK and 1 is closed. Anything else and it never showed.
        if (r.term == .exited and r.term.exited <= 1) return .ok;
    } else |_| {}
    // kdialog can't tell a second button from closing the window: only OK.
    const r = std.process.run(gpa, io, .{ .argv = &.{ "kdialog", "--title", m.title, "--msgbox", both } }) catch return error.NoMessageBox;
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    return if (r.term.success()) .ok else error.NoMessageBox;
}
