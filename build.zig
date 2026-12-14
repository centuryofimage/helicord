const std = @import("std");

/// Command-line tools under tools/. Each gets an exe and a `zig build <name>` run step.
const tools = [_][]const u8{ "anchor-scan", "fn-refs", "vtables" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    inline for (tools) |name| {
        const exe = b.addExecutable(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/" ++ name ++ ".zig"),
                .target = target,
                .optimize = optimize,
            }),
        });
        b.installArtifact(exe);

        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step(name, "Run " ++ name).dependOn(&run.step);
    }

    // The core, loaded into Phoenix. No libc: it allocates with Zig's own allocator.
    const core_module = b.createModule(.{
        .root_source_file = b.path("core/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const core = b.addLibrary(.{
        .name = "woycord",
        .linkage = .dynamic,
        .root_module = core_module,
    });
    b.installArtifact(core);

    const core_tests = b.addTest(.{ .root_module = core_module });
    b.step("test", "Run core tests").dependOn(&b.addRunArtifact(core_tests).step);
}
