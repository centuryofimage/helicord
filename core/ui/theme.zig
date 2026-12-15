//! Discord's theme colors by role, as 0xRRGGBBAA. Dark theme values for now;
//! reading the live theme from Discord is in todo.md.

pub const icon: u32 = 0xb5bac1ff;
pub const icon_hover: u32 = 0xdbdee1ff;
pub const danger: u32 = 0xf23f43ff;
pub const hover_bg: u32 = 0xffffff14;
pub const text: u32 = 0xf2f3f5ff;
pub const text_muted: u32 = 0xb5bac1ff;
pub const online: u32 = 0x23a55aff;
pub const idle: u32 = 0xf0b232ff;
pub const dnd: u32 = 0xf23f43ff;
pub const offline: u32 = 0x80848eff;

/// As GPUI takes colors.
pub fn hsla(c: u32) @import("element.zig").Hsla {
    return @import("mu.zig").hsla(.{ .r = @truncate(c >> 24), .g = @truncate(c >> 16), .b = @truncate(c >> 8), .a = @truncate(c) });
}
