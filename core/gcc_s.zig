//! What frida-gum takes from libgcc_s.so.1 on Linux, for the linker to see:
//! Zig doesn't come with that library. Discord brings the real one.

export fn _Unwind_Find_FDE() void {}
export fn _Unwind_GetIP() void {}
export fn _Unwind_SetIP() void {}
