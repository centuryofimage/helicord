//! Code hooks, behind one small interface so the backend can change.
//!
//! Backend: frida-gum (deps/frida-gum, statically linked), the engine under
//! Frida. The live scripts in tools/live run on the same engine, so what works
//! there behaves the same here. Only the few gum functions we use are
//! declared, by hand, instead of translating its 2 MB header.
//!
//! Don't run a frida script that hooks the same functions while the core is
//! loaded: two interceptors patching one function will fight.

const std = @import("std");

pub const Error = error{AttachFailed};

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

    /// Integer or pointer argument `n` of the hooked function (Win64: rcx,
    /// rdx, r8, r9, then the stack).
    pub fn arg(c: Context, n: u32) usize {
        return @intFromPtr(gum.gum_invocation_context_get_nth_argument(c.raw, n));
    }

    pub fn cpu(c: Context) *Cpu {
        return c.raw.cpu_context;
    }
};

var interceptor: ?*gum.Interceptor = null;
var listeners: [64]*gum.InvocationListener = undefined;
var listener_count: usize = 0;

pub fn init() void {
    if (interceptor != null) return;
    gum.gum_init_embedded();
    interceptor = gum.gum_interceptor_obtain();
}

/// Run `Hooks.enter(Context)` when `target` is called and `Hooks.leave(Context)`
/// when it returns; either may be left out. `target` is an absolute address.
pub fn attach(target: usize, comptime Hooks: type) Error!void {
    const Adapt = struct {
        fn enter(raw: *gum.InvocationContext, _: ?*anyopaque) callconv(.c) void {
            Hooks.enter(.{ .raw = raw });
        }
        fn leave(raw: *gum.InvocationContext, _: ?*anyopaque) callconv(.c) void {
            Hooks.leave(.{ .raw = raw });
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

/// Remove every hook. Code already inside a callback finishes first.
pub fn detachAll() void {
    const ic = interceptor orelse return;
    gum.gum_interceptor_begin_transaction(ic);
    for (listeners[0..listener_count]) |l| gum.gum_interceptor_detach(ic, l);
    gum.gum_interceptor_end_transaction(ic);
    for (listeners[0..listener_count]) |l| gum.g_object_unref(l);
    listener_count = 0;
}

/// frida-gum's C API, the part we use. Signatures from frida-gum.h of the
/// devkit in deps/ (2026-12-08).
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

    extern fn gum_init_embedded() void;
    extern fn gum_interceptor_obtain() *Interceptor;
    extern fn gum_make_call_listener(on_enter: ?Callback, on_leave: ?Callback, data: ?*anyopaque, destroy: ?*anyopaque) *InvocationListener;
    extern fn gum_interceptor_attach(self: *Interceptor, target: *anyopaque, listener: *InvocationListener, options: *const AttachOptions) c_int;
    extern fn gum_interceptor_detach(self: *Interceptor, listener: *InvocationListener) void;
    extern fn gum_interceptor_begin_transaction(self: *Interceptor) void;
    extern fn gum_interceptor_end_transaction(self: *Interceptor) void;
    extern fn gum_invocation_context_get_nth_argument(ctx: *InvocationContext, n: c_uint) ?*anyopaque;
    extern fn g_object_unref(object: *anyopaque) void;
};
