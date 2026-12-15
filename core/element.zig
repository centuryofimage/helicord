//! Our own GPUI elements: an `AnyElement` whose data and vtable are ours, so
//! GPUI lays out and paints it like any of its own (docs/design.md, "Drawing
//! our own UI").
//!
//! GPUI's `AnyElement` is an `ArenaBox<dyn ElementObject>`. In Discord's fork
//! it's four words (tools/live/any-element.js): an `Rc<Cell<bool>>` that says
//! the arena is still alive, the data pointer, the vtable, and a word that is
//! always 0. `ArenaBox` has no Drop, so nothing ever frees our data; the Rc
//! is cloned and dropped, so ours is immortal (rust.immortalRc).
//!
//! The vtable is `drop_in_place, size, align`, then the trait's methods in
//! declaration order: inner_element, request_layout, prepaint, paint,
//! layout_as_root. Each takes (&mut self, &mut Window, &mut App).

const std = @import("std");
const builds = @import("builds.zig");
const rust = @import("rust.zig");
const log = @import("log.zig");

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
const length_pixels: u32 = 0;

var style_template: [style_len]u8 = undefined;
var request_layout_fn: *const fn (window: *anyopaque, style: *[style_len]u8, begin: ?[*]const u64, end: ?[*]const u64, cx: *anyopaque) callconv(.c) u64 = undefined;
var layout_bounds_fn: *const fn (out: *Bounds, window: *anyopaque, layout_id: u64) callconv(.c) *Bounds = undefined;
var paint_quad_fn: *const fn (window: *anyopaque, quad: *const PaintQuad) callconv(.c) void = undefined;

pub fn init(b: *const builds.Build, at: *const fn (u64) usize) error{BadTemplate}!void {
    const hex = b.gpui.style_template.hex;
    if (hex.len != style_len * 2) return error.BadTemplate;
    _ = std.fmt.hexToBytes(&style_template, hex) catch return error.BadTemplate;
    request_layout_fn = @ptrFromInt(at(b.gpui.window_request_layout.va));
    layout_bounds_fn = @ptrFromInt(at(b.gpui.layout_bounds.va));
    paint_quad_fn = @ptrFromInt(at(b.gpui.paint_quad.va));
}

/// A box of one color, the first element of ours. Lives as long as the
/// process: GPUI keeps pointers to it between frames.
pub const Quad = struct {
    /// First, because inner_element hands this out as the `dyn Any` vtable.
    any_vtable: *const AnyVtable = &any_vtable,
    width: f32,
    height: f32,
    color: Hsla,
    radius: f32 = 0,
    layout_id: u64 = 0,
    bounds: Bounds = .{},
    painted: bool = false,

    pub fn any(self: *Quad) AnyElement {
        return .{ .valid = &valid, .data = self, .vtable = &quad_vtable };
    }

    fn requestLayout(self: *Quad, window: *anyopaque, cx: *anyopaque) callconv(.c) u64 {
        // The callee takes the Style by value and drops it; the template owns
        // nothing on the heap, so a copy is safe to give away.
        var style = style_template;
        writeLength(&style, style_size, self.width);
        writeLength(&style, style_size + 8, self.height);
        self.layout_id = request_layout_fn(window, &style, null, null, cx);
        if (!self.painted) log.info("element: quad laid out, layout id {d}", .{self.layout_id});
        return self.layout_id;
    }

    fn prepaint(self: *Quad, window: *anyopaque, _: *anyopaque) callconv(.c) void {
        _ = layout_bounds_fn(&self.bounds, window, self.layout_id);
    }

    fn paint(self: *Quad, window: *anyopaque, _: *anyopaque) callconv(.c) void {
        const q: PaintQuad = .{
            .background_solid = self.color,
            .bounds = self.bounds,
            .corner_radii = @splat(self.radius),
        };
        paint_quad_fn(window, &q);
        if (!self.painted) {
            self.painted = true;
            log.info("element: quad painted at {d:.1},{d:.1} size {d:.1}x{d:.1}", .{ q.bounds.x, q.bounds.y, q.bounds.w, q.bounds.h });
        }
    }
};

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

const quad_vtable: ElementVtable = .{
    .header = .{ .drop_in_place = &dropNothing, .size = @sizeOf(Quad), .alignment = @alignOf(Quad) },
    .inner_element = @ptrCast(&innerElement),
    .request_layout = @ptrCast(&Quad.requestLayout),
    .prepaint = @ptrCast(&Quad.prepaint),
    .paint = @ptrCast(&Quad.paint),
    .layout_as_root = @ptrCast(&layoutAsRoot),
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
    asm volatile (
        \\movq %%rcx, %%rax
        \\movq (%%rcx), %%rdx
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
