//! Code hooks, behind one small interface so the backend can change.
//!
//! Backend: frida-gum (build.zig.zon, statically linked), the engine under
//! Frida. The live scripts in tools/live run on the same engine, so what works
//! there behaves the same here. Only the few gum functions we use are
//! declared, by hand, instead of translating its 2 MB header.
//!
//! Don't run a frida script that hooks the same functions while the core is
//! loaded: two interceptors patching one function will fight.

const std = @import("std");
const builtin = @import("builtin");
const thread = @import("thread.zig");

pub const Error = error{ AttachFailed, ReplaceFailed };

/// Registers at the hook, as gum saved them (x86_64).
pub const Cpu = extern struct {
    rip: u64,
    r15: u64,
    r14: u64,
    r13: u64,
    r12: u64,
    r11: u64,
    r10: u64,
    r9: u64,
    r8: u64,
    rdi: u64,
    rsi: u64,
    rbp: u64,
    rsp: u64,
    rbx: u64,
    rdx: u64,
    rcx: u64,
    rax: u64,
    // gum has more after this (vector registers); we only read.
};

/// What a hook callback gets.
pub const Context = struct {
    raw: *gum.InvocationContext,

    /// Integer or pointer argument `n` of the hooked function, where the
    /// system's C convention puts it (Windows: rcx, rdx, r8, r9, then the
    /// stack; Linux: rdi, rsi, rdx, rcx, r8, r9, then the stack).
    pub fn arg(c: Context, n: u32) usize {
        return @intFromPtr(gum.gum_invocation_context_get_nth_argument(c.raw, n));
    }

    pub fn cpu(c: Context) *Cpu {
        return c.raw.cpu_context;
    }

    /// In a `leave` callback: make the hooked function return `value`.
    pub fn setReturn(c: Context, value: usize) void {
        gum.gum_invocation_context_replace_return_value(c.raw, @ptrFromInt(value));
    }
};

var interceptor: ?*gum.Interceptor = null;
var listeners: [64]*gum.InvocationListener = undefined;
var listener_count: usize = 0;
var replaced: [16]usize = undefined;
var replaced_count: usize = 0;

pub fn init() void {
    if (interceptor != null) return;
    gum.gum_init_embedded();
    interceptor = gum.gum_interceptor_obtain();
}

/// Where a hooked function is called from. `.any` is the safe answer.
pub const Thread = enum { ui, any };

/// Run `Hooks.enter` when `target` is called and `Hooks.leave` when it
/// returns; either may be left out. `target` is an absolute address.
///
/// `Hooks.thread` says where Discord calls it. On the UI thread the two get
/// `(thread.Ui, Context)`, and don't run if it turns out to be another one;
/// with `.any` they get only the Context, so they can't touch UI state.
pub fn attach(target: usize, comptime Hooks: type) Error!void {
    const Adapt = struct {
        fn enter(raw: *gum.InvocationContext, _: ?*anyopaque) callconv(.c) void {
            call(Hooks.enter, .{ .raw = raw });
        }
        fn leave(raw: *gum.InvocationContext, _: ?*anyopaque) callconv(.c) void {
            call(Hooks.leave, .{ .raw = raw });
        }
        fn call(comptime f: anytype, c: Context) void {
            switch (@as(Thread, Hooks.thread)) {
                .ui => f(thread.enter(@typeName(Hooks)) orelse return, c),
                .any => f(c),
            }
        }
    };
    const on_enter: ?gum.Callback = if (@hasDecl(Hooks, "enter")) &Adapt.enter else null;
    const on_leave: ?gum.Callback = if (@hasDecl(Hooks, "leave")) &Adapt.leave else null;

    const ic = interceptor orelse return error.AttachFailed;
    if (listener_count == listeners.len) return error.AttachFailed;
    const listener = gum.gum_make_call_listener(on_enter, on_leave, null, null);
    const options: gum.AttachOptions = .{};
    const rc = gum.gum_interceptor_attach(ic, @ptrFromInt(target), listener, &options);
    if (rc != 0) {
        gum.g_object_unref(listener);
        return error.AttachFailed;
    }
    listeners[listener_count] = listener;
    listener_count += 1;
}

/// Make calls to `target` run `replacement` instead, a function with the same
/// signature. Returns the address that runs the original. A replacement that
/// needs UI state asks `thread.enter` itself.
pub fn replace(target: usize, replacement: *const anyopaque) Error!usize {
    const ic = interceptor orelse return error.ReplaceFailed;
    if (replaced_count == replaced.len) return error.ReplaceFailed;
    var original: ?*anyopaque = null;
    const options: gum.ReplaceOptions = .{};
    if (gum.gum_interceptor_replace(ic, @ptrFromInt(target), @constCast(replacement), &original, &options) != 0) return error.ReplaceFailed;
    replaced[replaced_count] = target;
    replaced_count += 1;
    return @intFromPtr(original.?);
}

/// Remove every hook. Code already inside a callback finishes first.
pub fn detachAll() void {
    const ic = interceptor orelse return;
    gum.gum_interceptor_begin_transaction(ic);
    for (listeners[0..listener_count]) |l| gum.gum_interceptor_detach(ic, l);
    for (replaced[0..replaced_count]) |t| gum.gum_interceptor_revert(ic, @ptrFromInt(t));
    gum.gum_interceptor_end_transaction(ic);
    for (listeners[0..listener_count]) |l| gum.g_object_unref(l);
    listener_count = 0;
    replaced_count = 0;
}

/// frida-gum's C API, the part we use. Signatures from frida-gum.h of the
/// 17.31.1 devkit (2026-12-08).
const gum = struct {
    const Interceptor = opaque {};
    const InvocationListener = opaque {};
    const InvocationContext = extern struct {
        function: ?*anyopaque,
        cpu_context: *Cpu,
        system_error: c_int,
        backend: ?*anyopaque,
    };
    const Callback = *const fn (*InvocationContext, ?*anyopaque) callconv(.c) void;
    /// GumAttachOptions (GumInterceptorOptions inline, then two fields).
    /// All zero is the default, as in gum's own example.
    const AttachOptions = extern struct {
        scratch_register: c_int = 0,
        scenario: c_int = 0,
        relocation_policy: c_int = 0,
        write_redirect: ?*anyopaque = null,
        write_redirect_data: ?*anyopaque = null,
        redirect_space_hint: c_uint = 0,
        listener_function_data: ?*anyopaque = null,
        ignorability: c_int = 0,
    };
    /// GumReplaceOptions: GumInterceptorOptions inline, then replacement_data.
    const ReplaceOptions = extern struct {
        scratch_register: c_int = 0,
        scenario: c_int = 0,
        relocation_policy: c_int = 0,
        write_redirect: ?*anyopaque = null,
        write_redirect_data: ?*anyopaque = null,
        redirect_space_hint: c_uint = 0,
        replacement_data: ?*anyopaque = null,
    };

    extern fn gum_init_embedded() void;
    extern fn gum_interceptor_obtain() *Interceptor;
    extern fn gum_make_call_listener(on_enter: ?Callback, on_leave: ?Callback, data: ?*anyopaque, destroy: ?*anyopaque) *InvocationListener;
    extern fn gum_interceptor_attach(self: *Interceptor, target: *anyopaque, listener: *InvocationListener, options: *const AttachOptions) c_int;
    extern fn gum_interceptor_detach(self: *Interceptor, listener: *InvocationListener) void;
    extern fn gum_interceptor_begin_transaction(self: *Interceptor) void;
    extern fn gum_interceptor_end_transaction(self: *Interceptor) void;
    extern fn gum_invocation_context_get_nth_argument(ctx: *InvocationContext, n: c_uint) ?*anyopaque;
    extern fn gum_invocation_context_replace_return_value(ctx: *InvocationContext, value: ?*anyopaque) void;
    extern fn gum_interceptor_replace(self: *Interceptor, target: *anyopaque, replacement: *anyopaque, original: *?*anyopaque, options: *const ReplaceOptions) c_int;
    extern fn gum_interceptor_revert(self: *Interceptor, target: *anyopaque) void;
    const g_object_unref = @extern(*const fn (object: *anyopaque) callconv(.c) void, .{
        // Renamed in the Linux devkit, so it can't be mistaken for GLib's own.
        .name = if (builtin.os.tag == .windows) "g_object_unref" else "_frida_g_object_unref",
    });
};
