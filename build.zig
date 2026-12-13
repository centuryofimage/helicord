const std = @import("std");

/// Command-line tools under tools/. Each gets an exe and a `zig build <name>` run step.
const tools = [_][]const u8{ "anchor-scan", "fn-refs" };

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
}
