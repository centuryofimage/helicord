//! os.zig for Linux. No toolkit is on every system, so the dialogs come from
//! the desktop's own helper programs: zenity (GNOME, Xfce) or kdialog (KDE).

const std = @import("std");
const builtin = @import("builtin");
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

// ---- For the core ----------------------------------------------------------
//
// glibc's functions, declared here: Discord needs it anyway, and Zig's own
// wrappers want an Io.

const PATH_MAX = 4096;
const CDir = opaque {};
const DirEntry = extern struct { inode: u64, offset: i64, len: u16, kind: u8, name: [256]u8 };
const DlInfo = extern struct { file: ?[*:0]const u8, base: ?*anyopaque, symbol: ?[*:0]const u8, address: ?*anyopaque };
const Timespec = extern struct { s: i64, ns: i64 };
const Tm = extern struct { second: c_int, minute: c_int, hour: c_int, day: c_int, month: c_int, year: c_int, weekday: c_int, yearday: c_int, dst: c_int, offset: c_long, zone: ?[*:0]const u8 };
/// Packed on x86_64 only.
const EpollEvent = extern struct { events: u32, data: u64 align(if (builtin.cpu.arch == .x86_64) 4 else 8) };
const Iovec = extern struct { base: usize, len: usize };
const Argv = [*:null]const ?[*:0]const u8;

const c = struct {
    pub extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
    pub extern "c" fn close(fd: c_int) c_int;
    pub extern "c" fn read(fd: c_int, buf: [*]u8, len: usize) isize;
    pub extern "c" fn write(fd: c_int, buf: [*]const u8, len: usize) isize;
    pub extern "c" fn lseek(fd: c_int, offset: i64, whence: c_int) i64;
    pub extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
    pub extern "c" fn unlink(path: [*:0]const u8) c_int;
    pub extern "c" fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;
    pub extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
    pub extern "c" fn opendir(path: [*:0]const u8) ?*CDir;
    pub extern "c" fn readdir(dir: *CDir) ?*DirEntry;
    pub extern "c" fn closedir(dir: *CDir) c_int;
    pub extern "c" fn ioctl(fd: c_int, request: c_ulong, ...) c_int;
    pub extern "c" fn mprotect(address: *anyopaque, len: usize, protect: c_int) c_int;
    pub extern "c" fn process_vm_readv(pid: c_int, to: *const Iovec, to_count: c_ulong, from: *const Iovec, from_count: c_ulong, flags: c_ulong) isize;
    pub extern "c" fn getauxval(kind: c_ulong) c_ulong;
    pub extern "c" fn getpid() c_int;
    pub extern "c" fn _exit(code: c_int) noreturn;
    pub extern "c" fn dladdr(address: *const anyopaque, info: *DlInfo) c_int;
    pub extern "c" fn dlopen(path: [*:0]const u8, flags: c_int) ?*anyopaque;
    pub extern "c" fn dlsym(library: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
    pub extern "c" fn dlclose(library: *anyopaque) c_int;
    pub extern "c" fn clock_gettime(clock: c_int, t: *Timespec) c_int;
    pub extern "c" fn localtime_r(t: *const i64, tm: *Tm) ?*Tm;
    pub extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
    pub extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
    pub extern "c" fn unsetenv(name: [*:0]const u8) c_int;
    pub extern "c" fn posix_spawnp(pid: *c_int, file: [*:0]const u8, actions: ?*anyopaque, attributes: ?*anyopaque, argv: Argv, env: Argv) c_int;
    pub extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;
    pub extern "c" var environ: Argv;
    pub extern "c" fn eventfd(initial: c_uint, flags: c_int) c_int;
    pub extern "c" fn timerfd_create(clock: c_int, flags: c_int) c_int;
    pub extern "c" fn timerfd_settime(fd: c_int, flags: c_int, new: *const [2]Timespec, old: ?*[2]Timespec) c_int;
    pub extern "c" fn epoll_ctl(epoll: c_int, operation: c_int, fd: c_int, event: ?*const EpollEvent) c_int;
    pub extern "c" fn usleep(us: c_uint) c_int;
    pub extern "c" fn prctl(option: c_int, ...) c_int;
    pub extern "c" fn pause() c_int;
    pub extern "c" fn malloc(len: usize) ?*anyopaque;
    pub extern "c" fn free(p: ?*anyopaque) void;
    pub extern "c" fn malloc_usable_size(p: ?*anyopaque) usize;
};

const O_RDONLY = 0;
const O_WRONLY = 0o1;
const O_CREAT = 0o100;
const O_TRUNC = 0o1000;
const O_APPEND = 0o2000;
const O_NONBLOCK = 0o4000;
/// On everything we open: Discord starts other programs.
const O_CLOEXEC = 0o2000000;
const SEEK_SET = 0;
const SEEK_END = 2;
const POLLIN = 1;

/// The file this code was loaded from, not the exe.
pub fn libraryPath(buf: *os.PathBuffer) ?[]const u8 {
    var info: DlInfo = undefined;
    if (c.dladdr(@ptrCast(&libraryPath), &info) == 0) return null;
    const path = std.mem.span(info.file orelse return null);
    if (path.len > buf.len) return null;
    @memcpy(buf[0..path.len], path);
    return buf[0..path.len];
}

pub fn exists(path: [:0]const u8) bool {
    return c.access(path, 0) == 0;
}

pub fn readFile(gpa: std.mem.Allocator, path: [:0]const u8, max: usize) ?[]u8 {
    const fd = c.open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return null;
    defer _ = c.close(fd);
    const size = c.lseek(fd, 0, SEEK_END);
    // A folder opens too, and is as long as can be.
    if (size < 0 or size > max or c.lseek(fd, 0, SEEK_SET) != 0) return null;
    const out = gpa.alloc(u8, @intCast(size)) catch return null;
    var got: usize = 0;
    while (got < out.len) {
        const n = c.read(fd, out.ptr + got, out.len - got);
        if (n <= 0) {
            gpa.free(out);
            return null;
        }
        got += @intCast(n);
    }
    return out;
}

fn writeAll(fd: c_int, data: []const u8) bool {
    var done: usize = 0;
    while (done < data.len) {
        const n = c.write(fd, data.ptr + done, data.len - done);
        if (n <= 0) return false;
        done += @intCast(n);
    }
    return true;
}

pub fn writeFile(path: [:0]const u8, data: []const u8) bool {
    const fd = c.open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, @as(c_uint, 0o644));
    if (fd < 0) return false;
    const written = writeAll(fd, data);
    return c.close(fd) == 0 and written;
}

pub fn removeFile(path: [:0]const u8) void {
    _ = c.unlink(path);
}

pub fn renameFile(from: [:0]const u8, to: [:0]const u8) bool {
    return c.rename(from, to) == 0;
}

pub fn makeFolder(path: [:0]const u8) void {
    _ = c.mkdir(path, 0o755);
}

pub fn eachFile(folder: [:0]const u8, suffix: []const u8, context: anytype, f: fn (@TypeOf(context), []const u8) void) void {
    const DT_DIR = 4;
    const dir = c.opendir(folder) orelse return;
    defer _ = c.closedir(dir);
    while (c.readdir(dir)) |entry| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
        if (entry.kind != DT_DIR and std.mem.endsWith(u8, name, suffix)) f(context, name);
    }
}

pub const newline = "\n";

pub const Output = struct {
    fd: c_int,

    /// Starts over if the file is longer than `max`.
    pub fn append(path: [:0]const u8, max: usize) ?Output {
        const flags = O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC;
        const mode: c_uint = 0o644;
        const fd = c.open(path, flags, mode);
        if (fd < 0) return null;
        if (c.lseek(fd, 0, SEEK_END) <= max) return .{ .fd = fd };
        _ = c.close(fd);
        const again = c.open(path, flags | O_TRUNC, mode);
        return if (again < 0) null else .{ .fd = again };
    }

    pub fn stderr() ?Output {
        return .{ .fd = 2 };
    }

    pub fn write(o: Output, data: []const u8) void {
        _ = writeAll(o.fd, data);
    }

    pub fn close(o: Output) void {
        _ = c.close(o.fd);
    }
};

fn clock(which: c_int) Timespec {
    var t: Timespec = .{ .s = 0, .ns = 0 };
    _ = c.clock_gettime(which, &t);
    return t;
}

pub fn localTime() os.Time {
    const CLOCK_REALTIME = 0;
    const t = clock(CLOCK_REALTIME);
    var tm = std.mem.zeroes(Tm);
    _ = c.localtime_r(&t.s, &tm);
    return .{ .hour = @intCast(tm.hour), .minute = @intCast(tm.minute), .second = @intCast(tm.second), .ms = @intCast(@divTrunc(t.ns, 1_000_000)) };
}

pub fn unixTime() i64 {
    return clock(0).s;
}

pub fn localOffset(unix: i64) i64 {
    var tm = std.mem.zeroes(Tm);
    return if (c.localtime_r(&unix, &tm) == null) 0 else tm.offset;
}

/// Discord imports malloc and free from glibc, like us.
pub const rust_heap = struct {
    pub fn alloc(len: usize) ?usize {
        return @intFromPtr(c.malloc(len) orelse return null);
    }

    pub fn free(p: usize) void {
        c.free(@ptrFromInt(p));
    }

    pub fn owns(p: usize, len: usize) bool {
        return p % 16 == 0 and c.malloc_usable_size(@ptrFromInt(p)) >= len;
    }
};

pub fn now() u64 {
    return nowMicros() / 1000;
}

pub fn nowMicros() u64 {
    const CLOCK_MONOTONIC = 1;
    const t = clock(CLOCK_MONOTONIC);
    return @intCast(t.s * 1_000_000 + @divTrunc(t.ns, 1000));
}

pub fn hasEnv(name: [:0]const u8) bool {
    return c.getenv(name) != null;
}

pub fn setEnv(name: [:0]const u8, value: ?[:0]const u8) void {
    _ = if (value) |v| c.setenv(name, v, 1) else c.unsetenv(name);
}

/// prctl cuts off a long name; pthread_setname_np refuses it.
pub fn nameThread(name: [:0]const u8) void {
    const PR_SET_NAME = 15;
    _ = c.prctl(PR_SET_NAME, name.ptr);
}

pub fn park() noreturn {
    while (true) _ = c.pause();
}

pub const library_suffix = ".so";
pub const program_suffix = "";

pub const Library = struct {
    handle: *anyopaque,

    pub fn open(path: [:0]const u8) ?Library {
        const RTLD_NOW = 2;
        return .{ .handle = c.dlopen(path, RTLD_NOW) orelse return null };
    }

    pub fn symbol(l: Library, name: [:0]const u8) ?*const anyopaque {
        return c.dlsym(l.handle, name);
    }

    pub fn close(l: Library) void {
        _ = c.dlclose(l.handle);
    }
};

/// One mapping of this process.
const Mapping = struct { start: usize, end: usize, read: bool, write: bool, execute: bool };

/// struct procmap_query of linux/fs.h.
const MapQuery = extern struct {
    size: u64 = @sizeOf(MapQuery),
    flags: u64 = 0,
    address: u64,
    start: u64 = 0,
    end: u64 = 0,
    protect: u64 = 0,
    page_size: u64 = 0,
    offset: u64 = 0,
    inode: u64 = 0,
    device: [2]u32 = @splat(0),
    name_size: u32 = 0,
    build_id_size: u32 = 0,
    name: u64 = 0,
    build_id: u64 = 0,
};

/// /proc/self/maps, opened once. -1 before that, -2 if it can't be.
var maps_fd: std.atomic.Value(c_int) = .init(-1);

const Asked = union(enum) { mapping: Mapping, nothing_there, unsupported };

/// Linux 6.11 answers for one address. Before that there's only the text of
/// the file, all of it, which takes far too long to read for every pointer.
fn askKernel(p: usize) Asked {
    var fd = maps_fd.load(.monotonic);
    if (fd == -1) {
        fd = c.open("/proc/self/maps", O_RDONLY | O_CLOEXEC);
        if (fd < 0) fd = -2;
        if (maps_fd.cmpxchgStrong(-1, fd, .monotonic, .monotonic)) |other| {
            if (fd >= 0) _ = c.close(fd);
            fd = other;
        }
    }
    if (fd < 0) return .unsupported;
    const PROCMAP_QUERY: c_ulong = 3 << 30 | @sizeOf(MapQuery) << 16 | 'f' << 8 | 17;
    var q: MapQuery = .{ .address = p };
    if (c.ioctl(fd, PROCMAP_QUERY, &q) != 0)
        return if (std.c._errno().* == @backingInt(std.os.linux.E.NOENT)) .nothing_there else .unsupported;
    return .{ .mapping = .{ .start = q.start, .end = q.end, .read = q.protect & 1 != 0, .write = q.protect & 2 != 0, .execute = q.protect & 4 != 0 } };
}

/// The same from the text, a line a mapping: "start-end rwxp offset ...".
fn readMaps(p: usize) ?Mapping {
    const fd = c.open("/proc/self/maps", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return null;
    defer _ = c.close(fd);
    var line: [64]u8 = undefined;
    var len: usize = 0;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n <= 0) return null;
        for (buf[0..@intCast(n)]) |char| {
            if (char != '\n') {
                // What we want comes first; a long file name may be cut off.
                if (len < line.len) line[len] = char;
                len += 1;
                continue;
            }
            const m = parseMapping(line[0..@min(len, line.len)]) orelse return null;
            if (p >= m.start and p < m.end) return m;
            len = 0;
        }
    }
}

fn parseMapping(line: []const u8) ?Mapping {
    const dash = std.mem.indexOfScalar(u8, line, '-') orelse return null;
    const space = std.mem.indexOfScalarPos(u8, line, dash, ' ') orelse return null;
    if (line.len < space + 5) return null;
    return .{
        .start = std.fmt.parseInt(usize, line[0..dash], 16) catch return null,
        .end = std.fmt.parseInt(usize, line[dash + 1 .. space], 16) catch return null,
        .read = line[space + 1] == 'r',
        .write = line[space + 2] == 'w',
        .execute = line[space + 3] == 'x',
    };
}

/// The one mapping that holds all of [p, p+len).
fn mappingOf(p: usize, len: usize) ?Mapping {
    const m = switch (askKernel(p)) {
        .mapping => |m| m,
        .nothing_there => return null,
        .unsupported => readMaps(p) orelse return null,
    };
    return if (p >= m.start and p + len <= m.end) m else null;
}

pub fn readableRegion(p: usize, len: usize) ?os.Region {
    switch (askKernel(p)) {
        .mapping => |m| return if (m.read and p >= m.start and p + len <= m.end) .{ .start = m.start, .end = m.end } else null,
        .nothing_there => return null,
        .unsupported => {},
    }
    // Older kernels: have it copy a byte of each page, which fails without a
    // fault. Only those pages are known to be good then.
    const page = std.heap.pageSize();
    const from = std.mem.alignBackward(usize, p, page);
    const end = std.mem.alignForward(usize, p + len, page);
    var at = from;
    while (at < end) : (at += page) {
        var byte: u8 = undefined;
        if (c.process_vm_readv(c.getpid(), &.{ .base = @intFromPtr(&byte), .len = 1 }, 1, &.{ .base = at, .len = 1 }, 1, 0) != 1) return null;
    }
    return .{ .start = from, .end = end };
}

pub fn writable(p: usize, len: usize) bool {
    const m = mappingOf(p, len) orelse return false;
    return m.read and m.write and !m.execute;
}

pub fn writeConstant(p: usize, bytes: []const u8) bool {
    const m = mappingOf(p, bytes.len) orelse return false;
    const page = std.heap.pageSize();
    const from = std.mem.alignBackward(usize, p, page);
    const len = std.mem.alignForward(usize, p + bytes.len, page) - from;
    const before = @as(c_int, @intFromBool(m.read)) | @as(c_int, @intFromBool(m.write)) << 1 | @as(c_int, @intFromBool(m.execute)) << 2;
    if (c.mprotect(@ptrFromInt(from), len, 1 | 2) != 0) return false;
    // Volatile, or the compiler may drop a write to what it knows is constant.
    @memcpy(@as([*]volatile u8, @ptrFromInt(p)), bytes);
    _ = c.mprotect(@ptrFromInt(from), len, before);
    return true;
}

pub fn exeBase() usize {
    // The kernel says where the program headers are, and those follow the ELF
    // header on the first page.
    const AT_PHDR = 3;
    return std.mem.alignBackward(usize, c.getauxval(AT_PHDR), std.heap.pageSize());
}

pub fn show(path: [:0]const u8) bool {
    return spawn(&.{ "xdg-open", path }) != null;
}

pub fn openUrl(url: [:0]const u8) bool {
    if (!hasApp(url)) return false;
    return show(url);
}

/// GIO knows what xdg-open would pick. Without it, hope for the best.
fn hasApp(url: []const u8) bool {
    var scheme: [64:0]u8 = undefined;
    const len = std.mem.indexOfScalar(u8, url, ':') orelse return false;
    if (len == 0 or len >= scheme.len) return false;
    @memcpy(scheme[0..len], url[0..len]);
    scheme[len] = 0;
    const gio = Library.open("libgio-2.0.so.0") orelse return true;
    const find: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(gio.symbol("g_app_info_get_default_for_uri_scheme") orelse return true));
    const unref: *const fn (*anyopaque) callconv(.c) void = @ptrCast(@alignCast(gio.symbol("g_object_unref") orelse return true));
    unref(find(&scheme) orelse return false);
    return true;
}

/// speech-dispatcher, which starts itself when asked. Loaded when needed: not
/// everyone has it. It queues what it gets, also after we disconnect.
pub const Speaker = struct {
    connection: *anyopaque,
    f: Functions,

    const Functions = struct {
        spd_open: *const fn (client: [*:0]const u8, connection: ?[*:0]const u8, user: ?[*:0]const u8, mode: c_int) callconv(.c) ?*anyopaque,
        spd_close: *const fn (*anyopaque) callconv(.c) void,
        spd_say: *const fn (*anyopaque, priority: c_int, text: [*:0]const u8) callconv(.c) c_int,
        spd_set_volume: *const fn (*anyopaque, c_int) callconv(.c) c_int,
        spd_set_voice_rate: *const fn (*anyopaque, c_int) callconv(.c) c_int,
        spd_set_synthesis_voice: *const fn (*anyopaque, [*:0]const u8) callconv(.c) c_int,
    };

    pub fn open() ?Speaker {
        const library = Library.open("libspeechd.so.2") orelse return null;
        var f: Functions = undefined;
        inline for (@typeInfo(Functions).@"struct".field_names) |name|
            @field(f, name) = @ptrCast(@alignCast(library.symbol(name) orelse return null));
        const SPD_MODE_SINGLE = 0;
        return .{ .connection = f.spd_open("helicord", null, null, SPD_MODE_SINGLE) orelse return null, .f = f };
    }

    pub fn say(s: Speaker, speech: os.Speech) bool {
        // Waits for what's being said and doesn't cut it off.
        const SPD_MESSAGE = 2;
        var text: [1024]u8 = undefined;
        var voice: [128]u8 = undefined;
        if (speech.voice.len != 0) if (std.fmt.bufPrintSentinel(&voice, "{s}", .{speech.voice}, 0)) |name| {
            _ = s.f.spd_set_synthesis_voice(s.connection, name);
        } else |_| {};
        _ = s.f.spd_set_volume(s.connection, @trunc(std.math.clamp(speech.volume, 0, 1) * 200 - 100));
        _ = s.f.spd_set_voice_rate(s.connection, @trunc(speech.speed() * 100));
        return s.f.spd_say(s.connection, SPD_MESSAGE, std.fmt.bufPrintSentinel(&text, "{s}", .{speech.text}, 0) catch return false) >= 0;
    }

    pub fn close(s: Speaker) void {
        s.f.spd_close(s.connection);
    }
};

pub fn processId() u32 {
    return @intCast(c.getpid());
}

pub fn start(path: [:0]const u8) bool {
    return spawn(&.{path}) != null;
}

pub const Helper = struct {
    pid: c_int,

    pub fn start(path: [:0]const u8, comptime args: []const [:0]const u8) ?Helper {
        return .{ .pid = spawn(&([_][:0]const u8{path} ++ args[0..args.len].*)) orelse return null };
    }

    /// Also takes its exit code, or it would stay in the process list.
    pub fn running(h: Helper) bool {
        const WNOHANG = 1;
        return c.waitpid(h.pid, null, WNOHANG) == 0;
    }

    pub fn close(_: Helper) void {}
};

fn spawn(args: []const [:0]const u8) ?c_int {
    var argv: [4:null]?[*:0]const u8 = @splat(null);
    for (args, argv[0..args.len]) |arg, *to| to.* = arg;
    var pid: c_int = 0;
    return if (c.posix_spawnp(&pid, args[0], null, null, &argv, c.environ) == 0) pid else null;
}

/// Without exit handlers: Discord's other threads are still running.
pub fn exit() noreturn {
    c._exit(0);
}

/// The UI thread's loop is calloop, deep in Discord's own code. It calls us
/// through a hook on loop.dispatch, at the start of each round (`turn`). To
/// have a round when we want one, two descriptors of ours are in its epoll: one
/// for `wake`, one for timers.
pub const Loop = struct {
    /// Somebody has to call `turn`.
    pub const needs_turns = true;

    const no_deadline = std.math.maxInt(u64);
    var thread: std.Thread.Id = undefined;
    var wakeup: c_int = -1;
    var timers: c_int = -1;
    var posted: std.atomic.Value(bool) = .init(false);
    /// In milliseconds of `now`, by timer id.
    var deadlines: [128]u64 = @splat(no_deadline);
    var on_wake: *const fn () void = undefined;
    var on_ring: *const fn (usize) void = undefined;
    var joining = false;
    /// Discord's epoll, once we're in it; `closed` if we no longer want to be.
    var epoll: std.atomic.Value(c_int) = .init(-1);
    const closed = -2;

    /// `woken` runs after `wake`, once for several, and `rang` when a timer
    /// is up.
    pub fn open(comptime woken: fn () void, comptime rang: fn (id: usize) void) ?Loop {
        const CLOCK_MONOTONIC = 1;
        wakeup = c.eventfd(0, O_NONBLOCK | O_CLOEXEC);
        timers = c.timerfd_create(CLOCK_MONOTONIC, O_NONBLOCK | O_CLOEXEC);
        if (wakeup < 0 or timers < 0) return null;
        thread = std.Thread.getCurrentId();
        on_wake = &woken;
        on_ring = &rang;
        return .{};
    }

    /// Also drops its timers. The descriptors stay open, since another thread
    /// may be in `wake`.
    pub fn close(_: Loop) void {
        const EPOLL_CTL_DEL = 2;
        deadlines = @splat(no_deadline);
        const was = epoll.swap(closed, .acq_rel);
        if (was < 0) return;
        for ([_]c_int{ wakeup, timers }) |fd| _ = c.epoll_ctl(was, EPOLL_CTL_DEL, fd, null);
    }

    /// From any thread.
    pub fn wake(_: Loop) void {
        if (posted.swap(true, .acq_rel)) return;
        const one: u64 = 1;
        _ = c.write(wakeup, @ptrCast(&one), 8);
    }

    /// Rings once. `id` isn't 0.
    pub fn timer(_: Loop, id: usize, ms: u32) bool {
        if (id >= deadlines.len) return false;
        deadlines[id] = now() + ms;
        arm();
        return true;
    }

    /// For the next deadline. Setting it also takes back that it went off.
    fn arm() void {
        const TFD_TIMER_ABSTIME = 1;
        const next = std.mem.min(u64, &deadlines);
        const off: Timespec = .{ .s = 0, .ns = 0 };
        _ = c.timerfd_settime(timers, TFD_TIMER_ABSTIME, &.{ off, if (next == no_deadline) off else .{
            .s = @intCast(next / 1000),
            .ns = @intCast(next % 1000 * 1_000_000),
        } }, null);
    }

    /// Each time a loop of Discord's goes round, before it has anything
    /// borrowed. Does nothing on another thread than the one it's for.
    pub fn turn(_: Loop) void {
        if (std.Thread.getCurrentId() != thread) return;
        if (!joining) {
            joining = true;
            if (std.Thread.spawn(.{}, join, .{})) |t| t.detach() else |_| {}
        }
        if (posted.load(.acquire)) {
            var count: u64 = 0;
            _ = c.read(wakeup, @ptrCast(&count), 8);
            posted.store(false, .release);
            on_wake();
        }
        const t = now();
        var due = false;
        for (&deadlines, 0..) |*d, id| {
            if (d.* > t) continue;
            due = true;
            d.* = no_deadline;
            on_ring(id);
            // Closed by what it ran.
            if (epoll.load(.monotonic) == closed) return;
        }
        if (due) arm();
    }

    /// Put our descriptors in Discord's epoll: the one its UI thread is seen
    /// waiting on. The kernel says so to other threads of the same process.
    fn join() void {
        const wait_ms = 20;
        for (0..60_000 / wait_ms) |_| {
            if (waitingOn()) |fd| return add(fd);
            _ = c.usleep(wait_ms * 1000);
        }
    }

    fn waitingOn() ?c_int {
        var buf: [64]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buf, "/proc/self/task/{d}/syscall", .{thread}, 0) catch return null;
        const fd = c.open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) return null;
        defer _ = c.close(fd);
        var text: [256]u8 = undefined;
        const n = c.read(fd, &text, text.len);
        return if (n > 0) parseWait(text[0..@intCast(n)]) else null;
    }

    /// "281 0xe 0x7f.. ...": the system call and its arguments. "running" if
    /// it isn't in one.
    fn parseWait(line: []const u8) ?c_int {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const call = std.fmt.parseInt(u32, words.next() orelse return null, 10) catch return null;
        const SYS = std.os.linux.SYS;
        if (call != @backingInt(SYS.epoll_wait) and call != @backingInt(SYS.epoll_pwait) and call != @backingInt(SYS.epoll_pwait2)) return null;
        return std.fmt.parseInt(c_int, words.next() orelse return null, 0) catch null;
    }

    fn add(fd: c_int) void {
        const EPOLL_CTL_ADD = 1;
        // calloop looks for the source with the number in the upper half, and
        // skips the event when there's none.
        const data: u64 = 0xffff_fffe_0000_0000;
        if (epoll.cmpxchgStrong(-1, fd, .acq_rel, .monotonic) != null) return;
        for ([_]c_int{ wakeup, timers }) |ours| _ = c.epoll_ctl(fd, EPOLL_CTL_ADD, ours, &.{ .events = POLLIN, .data = data });
    }
};

/// Make this library one for LD_PRELOAD: `begin` runs on the main thread before
/// any of Discord's own code.
pub fn preload(comptime begin: fn () void) void {
    const Constructor = struct {
        fn run() callconv(.c) void {
            // Set by the launcher. Without it, this is a core that a running
            // one loaded.
            const before = c.getenv("HELICORD_LD_PRELOAD") orelse return;
            // Put LD_PRELOAD back, or everything Discord starts gets us too.
            if (before[0] == 0) setEnv("LD_PRELOAD", null) else setEnv("LD_PRELOAD", std.mem.span(before));
            setEnv("HELICORD_LD_PRELOAD", null);
            begin();
        }
        const pointer: *const fn () callconv(.c) void = &run;
    };
    @export(&Constructor.pointer, .{ .name = "helicord_constructor", .section = ".init_array" });
}

test "a line of /proc/self/maps" {
    const m = parseMapping("5cc985970000-5cc9948f1000 r-xp 0a457000 08:02 3014883       /home/").?;
    try std.testing.expectEqual(Mapping{ .start = 0x5cc985970000, .end = 0x5cc9948f1000, .read = true, .write = false, .execute = true }, m);
    try std.testing.expectEqual(null, parseMapping("5cc985970000"));
}

test "both ways to look up memory agree" {
    var here: u64 = 1;
    const p = @intFromPtr(&here);
    const m = readMaps(p).?;
    try std.testing.expect(m.read and m.write and !m.execute);
    switch (askKernel(p)) {
        .mapping => |k| try std.testing.expectEqual(m, k),
        .nothing_there => return error.TestUnexpectedResult,
        .unsupported => {},
    }
    try std.testing.expectEqual(104, @sizeOf(MapQuery));
}

test "which epoll a thread waits on" {
    try std.testing.expectEqual(14, Loop.parseWait("281 0xe 0x7ffd10 0x400 0xffffffff 0x0 0x8 0x7ffc 0x7f12\n").?);
    try std.testing.expectEqual(null, Loop.parseWait("202 0xe 0x7ffd10 0x400\n"));
    try std.testing.expectEqual(null, Loop.parseWait("running\n"));
}
