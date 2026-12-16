//! Our own GPUI elements: an `AnyElement` whose data and vtable are ours, so
//! GPUI lays out and paints it like any of its own (docs/design.md, "Drawing
//! our own UI").
//!
//! GPUI's `AnyElement` is an `ArenaBox<dyn ElementObject>`. In Discord's fork
//! it's four words (tools/live/probes/any-element.js): an `Rc<Cell<bool>>` that says
//! the arena is still alive, the data pointer, the vtable, and a word that is
//! always 0. `ArenaBox` has no Drop, so nothing ever frees our data; the Rc
//! is cloned and dropped, so ours is immortal (rust.immortalRc).
//!
//! The vtable is `drop_in_place, size, align`, then the trait's methods in
//! declaration order: inner_element, request_layout, prepaint, paint,
//! layout_as_root. Each takes (&mut self, &mut Window, &mut App).

const std = @import("std");
const builtin = @import("builtin");
const builds = @import("../builds.zig");
const rust = @import("../rust.zig");
const log = @import("../log.zig");
const font = @import("font.zig");
const text_mod = @import("text.zig");
const views = @import("views.zig");

pub const Bounds = extern struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };
pub const Hsla = extern struct { h: f32, s: f32, l: f32, a: f32 };

/// GPUI's `PaintQuad` (0x8c bytes), as Window::paint_quad takes it.
const PaintQuad = extern struct {
    border_style: u32 = 0,
    // Background: tag 0 is a solid color.
    background_tag: u32 = 0,
    background_color_space: u32 = 0,
    background_solid: Hsla,
    background_rest: [48]u8 = @splat(0),
    bounds: Bounds,
    corner_radii: [4]f32 = @splat(0),
    border_widths: [4]f32 = @splat(0),
    border_color: Hsla = .{ .h = 0, .s = 0, .l = 0, .a = 0 },

    comptime {
        std.debug.assert(@sizeOf(PaintQuad) == 0x8c);
        std.debug.assert(@offsetOf(PaintQuad, "bounds") == 0x4c);
    }
};

/// The four words of Discord's `AnyElement`.
pub const AnyElement = extern struct {
    valid: *const anyopaque,
    data: *anyopaque,
    vtable: *const anyopaque,
    zero: usize = 0,
};

const style_len = 0x278;
const style_size = 0x1d8; // Style.size: two Lengths, width then height
const style_flex_basis = 0x228; // a Length
const style_flex_grow = 0x260; // f32, then flex_shrink
const style_inset = 0x1b8; // four Lengths
const style_position = 0x26d; // u8: 0 Relative, 1 Absolute
/// u8: 0 Block, 1 Flex, 2 Grid, 3 None. The lab's types have it 2 higher: they
/// were built with debug assertions, which add two fields before it.
pub const style_display = 0x26f;
pub const display_none = 3;
const length_pixels: u32 = 0;
const length_fraction: u32 = 2; // of the parent; the template's flex_basis is one
const length_auto: u32 = 0xffffffff;

var style_template: [style_len]u8 = undefined;
var request_layout_fn: *const fn (window: *anyopaque, style: *[style_len]u8, begin: ?[*]const u64, end: ?[*]const u64, cx: *anyopaque) callconv(.c) u64 = undefined;
var layout_bounds_fn: *const fn (out: *Bounds, window: *anyopaque, layout_id: u64) callconv(.c) *Bounds = undefined;
var paint_quad_fn: *const fn (window: *anyopaque, quad: *const PaintQuad) callconv(.c) void = undefined;
/// Window::paint_svg. Returns anyhow::Result<()>: null for Ok.
var paint_svg_fn: *const fn (window: *anyopaque, bounds: *const Bounds, path: *SharedString, data: [*]const u8, len: usize, transform: *const Transform, color: *const Hsla, cx: *anyopaque) callconv(.c) ?*anyopaque = undefined;

/// GPUI's SharedString as Discord's fork has it (a SmolStr, 24 bytes): we
/// only make the inline form, first byte the length (at most 23), which owns
/// nothing, so paint_svg dropping it is a no-op.
const SharedString = extern struct { bytes: [24]u8 };

/// TransformationMatrix: rotation_scale (2x2, row-major), then translation.
const Transform = extern struct { m: [6]f32 };
const unit_transform: Transform = .{ .m = .{ 1, 0, 0, 1, 0, 0 } };

pub fn init(b: *const builds.Build, at: *const fn (u64) usize) error{BadTemplate}!void {
    const hex = b.gpui.style_template.hex;
    if (hex.len != style_len * 2) return error.BadTemplate;
    _ = std.fmt.hexToBytes(&style_template, hex) catch return error.BadTemplate;
    request_layout_fn = @ptrFromInt(at(b.gpui.window_request_layout.va));
    layout_bounds_fn = @ptrFromInt(at(b.gpui.layout_bounds.va));
    paint_quad_fn = @ptrFromInt(at(b.gpui.paint_quad.va));
    paint_svg_fn = @ptrFromInt(at(b.gpui.paint_svg.va));
}

/// Make a Style take no room. False if it doesn't look like one.
pub fn hideStyle(style: usize) bool {
    const display: *u8 = @ptrFromInt(style + style_display);
    if (display.* > display_none) return false;
    display.* = display_none;
    return true;
}

/// What our own elements have for `valid`.
pub fn immortal() *const anyopaque {
    return &valid;
}

/// What every element of ours starts with. Elements live as long as the
/// process: GPUI keeps pointers to them between frames.
pub const Base = struct {
    /// First, because inner_element hands this out as the `dyn Any` vtable.
    any_vtable: *const AnyVtable = &any_vtable,
    layout_id: u64 = 0,
    bounds: Bounds = .{},
};

/// The `AnyElement` for one of our elements. `T` has `base: Base` as its
/// first field and `size(*T) [2]f32` (a negative width: as wide as the parent) and `draw(*T, *Painter)`. With
/// `overlay(*T) bool` true, it covers its parent instead of having a size; with
/// `beside(*T) bool` true, it's off the parent's right edge and as tall as it.
pub fn any(comptime T: type, el: *T) AnyElement {
    comptime std.debug.assert(@offsetOf(T, "base") == 0);
    return .{ .valid = &valid, .data = el, .vtable = &Vtable(T).table };
}

fn Vtable(comptime T: type) type {
    return struct {
        fn requestLayout(el: *T, window: *anyopaque, cx: *anyopaque) callconv(.c) u64 {
            text_mod.setWindow(window);
            views.setApp(cx);
            // The callee takes the Style by value and drops it; the template
            // owns nothing on the heap, so a copy is safe to give away.
            var style = style_template;
            const s = el.size();
            if (s[0] < 0) {
                writeLength(&style, style_size, 1);
                std.mem.writeInt(u32, style[style_size..][0..4], length_fraction, .little);
            } else writeLength(&style, style_size, s[0]);
            writeLength(&style, style_size + 8, s[1]);
            // The template is `flex: 1`; ours keep the size they ask for.
            std.mem.writeInt(u32, style[style_flex_basis..][0..4], length_auto, .little);
            @memset(style[style_flex_grow..][0..8], 0);
            if (@hasDecl(T, "beside") and el.beside()) {
                // Absolute: top, right, bottom and left are 0, auto, 0, 100%.
                style[style_position] = 1;
                @memset(style[style_inset..][0..32], 0);
                std.mem.writeInt(u32, style[style_inset + 8 ..][0..4], length_auto, .little);
                writeLength(&style, style_inset + 24, 1);
                std.mem.writeInt(u32, style[style_inset + 24 ..][0..4], length_fraction, .little);
                @memset(style[style_size + 8 ..][0..8], 0);
                std.mem.writeInt(u32, style[style_size + 8 ..][0..4], length_auto, .little);
            } else if (@hasDecl(T, "overlay") and el.overlay()) {
                // Absolute, 0 from each side: covers the parent, takes no space.
                style[style_position] = 1;
                @memset(style[style_inset..][0..32], 0);
                @memset(style[style_size..][0..16], 0);
                std.mem.writeInt(u32, style[style_size..][0..4], length_auto, .little);
                std.mem.writeInt(u32, style[style_size + 8 ..][0..4], length_auto, .little);
            }
            el.base.layout_id = request_layout_fn(window, &style, null, null, cx);
            return el.base.layout_id;
        }

        fn prepaint(el: *T, window: *anyopaque, _: *anyopaque) callconv(.c) void {
            _ = layout_bounds_fn(&el.base.bounds, window, el.base.layout_id);
            if (@hasDecl(T, "prepared")) el.prepared(window);
        }

        fn paint(el: *T, window: *anyopaque, cx: *anyopaque) callconv(.c) void {
            var p: Painter = .{ .window = window, .cx = cx, .origin = el.base.bounds };
            el.draw(&p);
        }

        const table: ElementVtable = .{
            .header = .{ .drop_in_place = &dropNothing, .size = @sizeOf(T), .alignment = @alignOf(T) },
            .inner_element = @ptrCast(&innerElement),
            .request_layout = @ptrCast(&requestLayout),
            .prepaint = @ptrCast(&prepaint),
            .paint = @ptrCast(&paint),
            .layout_as_root = @ptrCast(&layoutAsRoot),
        };
    };
}

/// Drawing, relative to an element's own bounds.
pub const Painter = struct {
    window: *anyopaque,
    /// &App, which some of GPUI's paint calls want.
    cx: *anyopaque,
    origin: Bounds,
    quads: u32 = 0,
    /// Nothing is drawn outside this, in the same coordinates as `rect`.
    clip: ?Bounds = null,

    pub fn rect(p: *Painter, x0: f32, y0: f32, w0: f32, h0: f32, color: Hsla, radius: f32) void {
        var x = x0;
        var y = y0;
        var w = w0;
        var h = h0;
        if (p.clip) |c| {
            const x1 = @min(x + w, c.x + c.w);
            const y1 = @min(y + h, c.y + c.h);
            x = @max(x, c.x);
            y = @max(y, c.y);
            if (x1 <= x or y1 <= y) return;
            w = x1 - x;
            h = y1 - y;
        }
        const q: PaintQuad = .{
            .background_solid = color,
            .bounds = .{ .x = p.origin.x + x, .y = p.origin.y + y, .w = w, .h = h },
            .corner_radii = @splat(@min(radius, w / 2, h / 2)),
        };
        paint_quad_fn(p.window, &q);
        p.quads += 1;
    }

    /// An SVG drawn in one color: GPUI rasterizes it (resvg) into its sprite
    /// atlas, keyed by a hash of the text and the size, so it's parsed once.
    /// Scaled to fit the box and centered in it. Not clipped by `clip`.
    pub fn svg(p: *Painter, x: f32, y: f32, w: f32, h: f32, source: []const u8, color: Hsla) void {
        if (source.len == 0) return;
        var key = svgKey(source);
        const b: Bounds = .{ .x = p.origin.x + x, .y = p.origin.y + y, .w = w, .h = h };
        if (paint_svg_fn(p.window, &b, &key, source.ptr, source.len, &unit_transform, &color, p.cx)) |_| {
            // The error (an anyhow::Error) is leaked; it only happens for
            // SVG that doesn't parse.
            if (!svg_failed_logged) log.info("element: an SVG didn't render", .{});
            svg_failed_logged = true;
        }
    }

    /// One line of text, top left at (x, y), each font pixel `scale` wide.
    pub fn text(p: *Painter, x: f32, y: f32, s: []const u8, f: *const font.Font, scale: f32, color: Hsla) void {
        var pen = x;
        for (s) |c| {
            const g = f.glyph(c);
            const gx = pen + @as(f32, @floatFromInt(g.left)) * scale;
            const gy = y + @as(f32, @floatFromInt(@as(i16, f.ascent) - g.ascent)) * scale;
            for (g.rects) |r| {
                p.rect(gx + @as(f32, @floatFromInt(r.x)) * scale, gy + @as(f32, @floatFromInt(r.y)) * scale, @as(f32, @floatFromInt(r.w)) * scale, @as(f32, @floatFromInt(r.h)) * scale, color, 0);
            }
            pen += @as(f32, @floatFromInt(g.advance)) * scale;
        }
    }
};

var svg_failed_logged = false;

/// "heli:" and 16 hex digits of the source's hash, inline (21 of 23 bytes).
fn svgKey(source: []const u8) SharedString {
    var key: SharedString = .{ .bytes = @splat(0) };
    const name = std.fmt.bufPrint(key.bytes[1..], "heli:{x:0>16}", .{std.hash.Wyhash.hash(0, source)}) catch unreachable;
    key.bytes[0] = @intCast(name.len);
    return key;
}

test "svg keys are inline SharedStrings" {
    const k = svgKey("<svg/>");
    try std.testing.expectEqual(@as(u8, 21), k.bytes[0]);
    try std.testing.expectEqualStrings("heli:", k.bytes[1..6]);
}

/// A box of one color.
pub const Quad = struct {
    base: Base = .{},
    width: f32,
    height: f32,
    color: Hsla,
    radius: f32 = 0,

    pub fn size(self: *Quad) [2]f32 {
        return .{ self.width, self.height };
    }

    pub fn draw(self: *Quad, p: *Painter) void {
        p.rect(0, 0, self.width, self.height, self.color, self.radius);
    }
};

/// One line of text.
pub const Text = struct {
    base: Base = .{},
    text: []const u8,
    face: *const text_mod.Face,
    color: Hsla,

    pub fn size(self: *Text) [2]f32 {
        return .{ self.face.width(self.text), @floatFromInt(self.face.lineHeight()) };
    }

    pub fn draw(self: *Text, p: *Painter) void {
        self.face.draw(p, 0, 0, self.text, self.color);
    }
};

pub const white: Hsla = .{ .h = 0, .s = 0, .l = 1, .a = 1 };

fn writeLength(style: *[style_len]u8, off: usize, px: f32) void {
    std.mem.writeInt(u32, style[off..][0..4], length_pixels, .little);
    std.mem.writeInt(u32, style[off + 4 ..][0..4], @bitCast(px), .little);
}

/// `Rc<Cell<bool>>` holding true: "the arena is alive". A var: Rust writes
/// the counts on every clone and drop (as a const it crashed Discord at the
/// end of the first frame, writing to read-only memory).
var valid = rust.immortalRc(u8, 1);

const ElementVtable = extern struct {
    header: rust.VtableHeader,
    inner_element: *const anyopaque,
    request_layout: *const anyopaque,
    prepaint: *const anyopaque,
    paint: *const anyopaque,
    layout_as_root: *const anyopaque,
};

/// `dyn Any`'s vtable: header, then type_id.
const AnyVtable = extern struct {
    header: rust.VtableHeader,
    type_id: *const anyopaque,
};
const any_vtable: AnyVtable = .{
    .header = .{ .drop_in_place = &dropNothing, .size = 0, .alignment = 1 },
    .type_id = @ptrCast(&typeId),
};

fn dropNothing(_: *anyopaque) callconv(.c) void {}

// The next three return two words, which Rust puts in rax:rdx (x86_64) and
// C has no way to say, so they're written out.

/// `inner_element(&mut self) -> &mut dyn Any`: self, and the Any vtable kept
/// in self's first word. Only downcasts use it, and none will match ours.
fn innerElement() callconv(.naked) noreturn {
    if (builtin.os.tag == .windows) asm volatile (
        \\movq %%rcx, %%rax
        \\movq (%%rcx), %%rdx
        \\retq
    ) else asm volatile (
        \\movq %%rdi, %%rax
        \\movq (%%rdi), %%rdx
        \\retq
    );
}

/// `type_id(&self) -> TypeId` (128 bits): a constant no Rust type has.
fn typeId() callconv(.naked) noreturn {
    asm volatile (
        \\movabsq $0x64726f6379786f77, %%rax
        \\movabsq $0x746e656d656c6531, %%rdx
        \\retq
    );
}

/// `layout_as_root(..) -> Size<Pixels>`: only for an element at the root of
/// a window, which ours never are. Returns 0 x 0.
fn layoutAsRoot() callconv(.naked) noreturn {
    asm volatile (
        \\xorps %%xmm0, %%xmm0
        \\xorps %%xmm1, %%xmm1
        \\xorl %%eax, %%eax
        \\xorl %%edx, %%edx
        \\retq
    );
}
