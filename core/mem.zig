//! Reading memory we don't fully trust without crashing Discord.
//!
//! Some reads follow pointers that are only usually valid (the Interactivity
//! pointer next to a Div's children is something else in about 15% of layout
//! calls). The frida prototypes caught the fault; native code can't, so check
//! first. Asking is a system call, so readable regions are cached: a few
//! heap regions hold nearly everything we read.
//!
//! Add to such a pointer with `+%`: a garbage one can be near the top of the
//! address space, and `+` would overflow and abort Discord before the check
//! gets to see it.

const std = @import("std");
const os = @import("os");

/// Small and per thread: layout runs on one thread, and no locking keeps the
/// hot path short.
threadlocal var cache: [16]os.Region = @splat(.{ .start = 0, .end = 0 });
threadlocal var next_slot: usize = 0;

/// True if [p, p+len) can be read. Regions can be freed later, so callers
/// read right after checking and don't keep the answer.
pub fn readable(p: usize, len: usize) bool {
    if (p < 0x10000 or p > 0x7fff_ffff_ffff or len == 0) return false;
    const end = std.math.add(usize, p, len) catch return false;
    for (&cache) |r| {
        if (p >= r.start and end <= r.end) return true;
    }
    cache[next_slot] = os.readableRegion(p, len) orelse return false;
    next_slot = (next_slot + 1) % cache.len;
    return true;
}

/// True if [p, p+len) is in one region that can be written. Not cached.
pub fn writable(p: usize, len: usize) bool {
    if (p < 0x10000 or p > 0x7fff_ffff_ffff or len == 0) return false;
    return os.writable(p, len);
}

/// Drop the cache. Called once per layout pass, so a region freed between
/// passes is never trusted.
pub fn forget() void {
    cache = @splat(.{ .start = 0, .end = 0 });
}

/// Read a T at `p` if it's readable.
pub fn read(comptime T: type, p: usize) ?T {
    if (!readable(p, @sizeOf(T))) return null;
    return @as(*align(1) const T, @ptrFromInt(p)).*;
}
