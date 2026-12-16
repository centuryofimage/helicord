//! Reading memory we don't fully trust without crashing Discord.
//!
//! Some reads follow pointers that are only usually valid (the Interactivity
//! pointer next to a Div's children is something else in about 15% of layout
//! calls). The frida prototypes caught the fault; native code can't, so check
//! first. VirtualQuery is a system call, so readable regions are cached: a few
//! heap regions hold nearly everything we read.
//!
//! Add to such a pointer with `+%`: a garbage one can be near the top of the
//! address space, and `+` would overflow and abort Discord before the check
//! gets to see it.
//!
//! Windows only so far.

const std = @import("std");

const MemoryBasicInformation = extern struct {
    base: usize,
    allocation_base: usize,
    allocation_protect: u32,
    partition_id: u16,
    region_size: usize,
    state: u32,
    protect: u32,
    kind: u32,
};
extern "kernel32" fn VirtualQuery(address: ?*const anyopaque, info: *MemoryBasicInformation, len: usize) callconv(.winapi) usize;

const MEM_COMMIT = 0x1000;
const PAGE_NOACCESS = 0x01;
const PAGE_GUARD = 0x100;

const Region = struct { start: usize, end: usize };

/// Small and per thread: layout runs on one thread, and no locking keeps the
/// hot path short.
threadlocal var cache: [16]Region = @splat(.{ .start = 0, .end = 0 });
threadlocal var next_slot: usize = 0;

/// True if [p, p+len) can be read. Regions can be freed later, so callers
/// read right after checking and don't keep the answer.
pub fn readable(p: usize, len: usize) bool {
    if (p < 0x10000 or p > 0x7fff_ffff_ffff or len == 0) return false;
    const end = std.math.add(usize, p, len) catch return false;
    for (&cache) |r| {
        if (p >= r.start and end <= r.end) return true;
    }
    var info: MemoryBasicInformation = undefined;
    if (VirtualQuery(@ptrFromInt(p), &info, @sizeOf(MemoryBasicInformation)) == 0) return false;
    if (info.state != MEM_COMMIT) return false;
    if (info.protect & (PAGE_NOACCESS | PAGE_GUARD) != 0 or info.protect == 0) return false;
    const region: Region = .{ .start = info.base, .end = info.base + info.region_size };
    if (end > region.end) return false;
    cache[next_slot] = region;
    next_slot = (next_slot + 1) % cache.len;
    return true;
}

/// True if [p, p+len) is in one region that can be written. Not cached.
pub fn writable(p: usize, len: usize) bool {
    if (p < 0x10000 or p > 0x7fff_ffff_ffff or len == 0) return false;
    var info: MemoryBasicInformation = undefined;
    if (VirtualQuery(@ptrFromInt(p), &info, @sizeOf(MemoryBasicInformation)) == 0) return false;
    const PAGE_READWRITE = 0x04;
    return info.state == MEM_COMMIT and info.protect == PAGE_READWRITE and p + len <= info.base + info.region_size;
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
