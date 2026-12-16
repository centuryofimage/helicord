const std = @import("std");

/// Command-line tools under tools/. Each gets an exe and a `zig build <name>` run step.
const tools = [_][]const u8{ "anchor-scan", "find-fn", "port-build", "fn-refs", "cross-port", "vtables", "pe-info" };

/// The one version number: core, launcher, installer and release name.
const version = @import("build.zig.zon").version;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Shared by the launcher, the installer and the core: which exe a build file is
    // for. No target of its own, so it builds for whoever imports it.
    const build_id = b.createModule(.{ .root_source_file = b.path("launcher/build_id.zig") });

    const find_discord = b.createModule(.{ .root_source_file = b.path("launcher/find_linux.zig") });

    const tools_step = b.step("tools", "Build only the command-line tools");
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
        tools_step.dependOn(&b.addInstallArtifact(exe, .{}).step);

        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step(name, "Run " ++ name).dependOn(&run.step);
    }

    const version_module = b.createModule(.{
        .root_source_file = b.addWriteFiles().add("version.zig", "pub const string = \"" ++ version ++ "\";\n"),
    });
    const pe = b.createModule(.{
        .root_source_file = b.path("tools/pe.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The core, loaded into Phoenix. Windows: built for the MSVC ABI because it
    // links the frida-gum devkit (build.zig.zon, see AGENTS.md), which is an MSVC
    // static library built with /MT. Linux: for an older glibc than any
    // distribution Discord supports, whatever -Dtarget says the launcher links.
    const linux = target.result.os.tag == .linux;
    const core_target = b.resolveTargetQuery(if (linux)
        .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu, .glibc_version = .{ .major = 2, .minor = 31, .patch = 0 } }
    else
        .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .msvc });
    const frida_gum = if (linux)
        (b.lazyDependency("frida_gum_linux", .{}) orelse return).path("libfrida-gum.a")
    else
        (b.lazyDependency("frida_gum", .{}) orelse return).path("frida-gum.lib");
    const build_files = b.path(if (linux) "builds/linux-x64" else "builds");
    // No target of its own either: the launcher's isn't always the core's.
    const os = b.createModule(.{ .root_source_file = b.path("os/os.zig") });
    const core_module = b.createModule(.{
        .root_source_file = b.path("core/main.zig"),
        .target = core_target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "build_id", .module = build_id },
            .{ .name = "os", .module = os },
            .{ .name = "version", .module = version_module },
        },
    });
    addBuildFiles(b, core_module, build_files);
    // microui (core/ui/microui): compiled as C, its header read through translate-c.
    // Its command list packs variable-length text commands back to back, so
    // commands sit at unaligned addresses; the alignment sanitizer would trap.
    const microui = b.addTranslateC(.{
        .root_source_file = b.path("core/ui/microui/microui.h"),
        .target = core_target,
        .optimize = optimize,
    });
    core_module.addImport("microui", microui.createModule());
    core_module.addCSourceFile(.{ .file = b.path("core/ui/microui/microui.c"), .flags = &.{ "-std=c99", "-fno-sanitize=alignment" } });
    // The plugin API (api/helicord.h) and the plugins built into the core.
    const helicord_h = b.addTranslateC(.{
        .root_source_file = b.path("api/helicord.h"),
        .target = core_target,
        .optimize = optimize,
    }).createModule();
    core_module.addImport("helicord_h", helicord_h);
    const test_step = b.step("test", "Run core, plugin, launcher and installer tests");
    addBundledPlugins(b, core_module, helicord_h, addOniguruma(b, core_target, optimize), test_step);
    core_module.addObjectFile(frida_gum);
    // What frida-gum.h pulls in with #pragma comment(lib), plus Windows basics.
    const core_libs: []const []const u8 = if (linux)
        &.{ "dl", "m", "pthread", "resolv", "rt" }
    else
        &.{ "dnsapi", "iphlpapi", "psapi", "shlwapi", "winmm", "ws2_32", "advapi32", "ole32", "user32", "shell32" };
    for (core_libs) |lib|
        core_module.linkSystemLibrary(lib, .{});
    const core = b.addLibrary(.{
        .name = "helicord",
        .linkage = .dynamic,
        .root_module = core_module,
        // Zig's own x86 backend, the default in debug builds for Linux, doesn't
        // know every instruction in element.zig.
        .use_llvm = true,
    });
    // Loaded before Discord, so anything else it exported would replace
    // Discord's own function of that name.
    if (linux) {
        core.setVersionScript(b.path("core/linux.map"));
        // Find out here that a symbol is missing, not when Discord starts.
        core.link_z_defs = true;
        core_module.linkLibrary(b.addLibrary(.{
            .name = "gcc_s",
            .linkage = .dynamic,
            .version = .{ .major = 1, .minor = 0, .patch = 0 },
            .root_module = b.createModule(.{ .root_source_file = b.path("core/gcc_s.zig"), .target = core_target, .optimize = .ReleaseSmall }),
        }));
    }
    b.installArtifact(core);
    b.step("core", "Build only the core, also for Linux: -Dtarget=x86_64-linux-musl").dependOn(&b.addInstallArtifact(core, .{}).step);

    // Draws the Helicord page to HTML without Discord (core/preview.zig).
    const preview_module = b.createModule(.{
        .root_source_file = b.path("core/preview.zig"),
        .target = core_target,
        .optimize = optimize,
        .link_libc = true,
    });
    for (core_module.import_table.keys(), core_module.import_table.values()) |name, m| preview_module.addImport(name, m);
    preview_module.addCSourceFile(.{ .file = b.path("core/ui/microui/microui.c"), .flags = &.{ "-std=c99", "-fno-sanitize=alignment" } });
    preview_module.addObjectFile(frida_gum);
    for (core_libs) |lib| preview_module.linkSystemLibrary(lib, .{});
    if (!linux) preview_module.linkSystemLibrary("gdi32", .{});
    const preview = b.addRunArtifact(b.addExecutable(.{ .name = "helicord-preview", .root_module = preview_module, .use_llvm = true }));
    preview.addPassthruArgs();
    b.step("preview", "Draw the Helicord page to an HTML file").dependOn(&preview.step);

    // Starts Discord with the core loaded (launcher/main.zig). A GUI-subsystem
    // exe, so a shortcut to it doesn't flash a console window.
    const launcher_module = b.createModule(.{
        .root_source_file = b.path("launcher/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "build_id", .module = build_id },
            .{ .name = "os", .module = os },
            .{ .name = "find_discord", .module = find_discord },
            .{ .name = "pe", .module = pe },
            .{ .name = "version", .module = version_module },
        },
    });
    const launcher = b.addExecutable(.{
        .name = "helicord-launcher",
        .root_module = launcher_module,
        .win32_manifest = b.path("os/windows.manifest"),
    });
    launcher.subsystem = .windows;
    b.installArtifact(launcher);
    b.step("launcher", "The same for the launcher").dependOn(&b.addInstallArtifact(launcher, .{}).step);

    const install_imports = [_]std.Build.Module.Import{
        .{ .name = "find_discord", .module = find_discord },
        .{ .name = "build_id", .module = build_id },
        .{ .name = "version", .module = version_module },
    };
    const installer = b.addExecutable(.{
        .name = "helicord-install",
        .root_module = b.createModule(.{
            .root_source_file = b.path("install/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &install_imports,
        }),
    });
    b.installArtifact(installer);
    addSetupWindow(b, core_target, optimize, &install_imports);
    // The installer finds build files in zig-out/builds.
    b.installDirectory(.{
        .source_dir = build_files,
        .install_dir = .prefix,
        .install_subdir = "builds",
        .include_extensions = &.{".toml"},
    });

    const core_tests = b.addTest(.{ .root_module = core_module, .use_llvm = true });
    // Build files and the build_id parser also get tested on the host.
    test_step.dependOn(&b.addRunArtifact(core_tests).step);
    const launcher_tests = b.addTest(.{ .root_module = launcher_module });
    test_step.dependOn(&b.addRunArtifact(launcher_tests).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("os/os.zig"),
        .target = core_target,
        .optimize = optimize,
        .link_libc = true,
    }), .use_llvm = true })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("launcher/find_linux.zig"),
        .target = target,
        .optimize = optimize,
    }) })).step);
    const setup_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("install/setup.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &install_imports,
    }) });
    test_step.dependOn(&b.addRunArtifact(setup_tests).step);
}

/// helicord-setup.exe, the installer window (install/gui), built by `zig build
/// setup`. Not part of the default build: it needs wxWidgets, which
/// tools/release/wx.py fetches and builds into local/deps/wxwidgets. The core's
/// target, because that's how wxWidgets is built.
fn addSetupWindow(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, imports: []const std.Build.Module.Import) void {
    const module = b.createModule(.{
        .root_source_file = b.path("install/capi.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = imports,
    });
    if (target.result.os.tag == .linux) addWxGtk(b, module) else {
        const wx_flags = [_][]const u8{ "-std=c++17", "-D__WXMSW__", "-D_UNICODE", "-DUNICODE", "-DNDEBUG", "-DwxDEBUG_LEVEL=0", "-D_CRT_SECURE_NO_WARNINGS" };
        module.addCSourceFile(.{ .file = b.path("install/gui/main.cpp"), .flags = &wx_flags });
        module.addWin32ResourceFile(.{
            .file = b.path("install/gui/setup.rc"),
            .include_paths = &.{ b.path("local/deps/wxwidgets/include"), b.path("local/deps/wxwidgets/lib/vc_x64_lib/mswu") },
        });
        module.addIncludePath(b.path("local/deps/wxwidgets/include"));
        module.addIncludePath(b.path("local/deps/wxwidgets/lib/vc_x64_lib/mswu"));
        module.addObjectFile(b.path("local/deps/wxwidgets/lib/vc_x64_lib/wxmsw34u.lib"));
        for ([_][]const u8{ "kernel32", "user32", "gdi32", "gdiplus", "msimg32", "comdlg32", "winspool", "winmm", "shell32", "shlwapi", "comctl32", "ole32", "oleaut32", "uuid", "rpcrt4", "advapi32", "version", "ws2_32", "wininet", "oleacc", "uxtheme", "winhttp" }) |lib|
            module.linkSystemLibrary(lib, .{});
    }
    const exe = b.addExecutable(.{ .name = "helicord-setup", .root_module = module });
    // This machine's GTK wants a newer glibc than we do, and the user's comes
    // with its own.
    exe.linker_allow_shlib_undefined = true;
    exe.subsystem = .windows;
    b.step("setup", "Build the installer window (needs tools/release/wx.py first)").dependOn(&b.addInstallArtifact(exe, .{}).step);
}

/// wxWidgets on Linux: static, over the system's GTK 3. Built there rather
/// than cross-compiled, because it needs GTK's headers and libraries.
fn addWxGtk(b: *std.Build, module: *std.Build.Module) void {
    const wx = "local/deps/wxwidgets/";
    module.addCSourceFile(.{
        .file = b.path("install/gui/main.cpp"),
        .flags = &.{
            "-std=c++17", "-D__WXGTK__",  "-D__WXGTK3__", "-D_FILE_OFFSET_BITS=64", "-DNDEBUG", "-DwxDEBUG_LEVEL=0",
            // GTK's headers include X11's, which are there.
            "-idirafter", "/usr/include",
        },
    });
    module.link_libcpp = true;
    module.addIncludePath(b.path(wx ++ "include/wx-3.4"));
    module.addIncludePath(b.path(wx ++ "lib/wx/include/gtk3-unicode-static-3.4"));
    module.addObjectFile(b.path(wx ++ "lib/libwx_gtk3u-3.4.a"));
    module.addLibraryPath(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu" });
    module.linkSystemLibrary("gtk+-3.0", .{ .use_pkg_config = .force });
    // GTK uses all of these itself, so nobody has to install them for us.
    for ([_][]const u8{ "X11", "wayland-client", "xkbcommon", "fontconfig", "pangoft2-1.0" }) |lib| module.linkSystemLibrary(lib, .{ .use_pkg_config = .no });
}

/// The regex engine (build.zig.zon), with its header as a module that brings the
/// library along. Only the encoding we use, UTF-8, is built.
fn addOniguruma(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const src = b.dependency("oniguruma", .{}).path("src");
    const config = if (target.result.os.tag == .windows)
        "#define HAVE_STDINT_H 1\n#define SIZEOF_LONG 4\n"
    else
        "#define HAVE_STDINT_H 1\n#define HAVE_ALLOCA_H 1\n#define HAVE_SYS_TYPES_H 1\n#define HAVE_UNISTD_H 1\n#define SIZEOF_LONG 8\n";
    const lib = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    lib.addIncludePath(b.addWriteFiles().add("config.h", b.fmt(
        "{s}#define SIZEOF_INT 4\n#define SIZEOF_LONG_LONG 8\n#define SIZEOF_VOIDP 8\n#define SIZEOF_SIZE_T 8\n",
        .{config},
    )).dirname());
    lib.addIncludePath(src);
    lib.addCSourceFiles(.{
        .root = src,
        .files = &.{
            "regparse.c",           "regcomp.c",           "regexec.c",           "regenc.c",            "regerror.c", "regext.c",
            "regsyntax.c",          "regtrav.c",           "regversion.c",        "st.c",                "unicode.c",  "utf8.c",
            "unicode_unfold_key.c", "unicode_fold1_key.c", "unicode_fold2_key.c", "unicode_fold3_key.c", "ascii.c",    "onig_init.c",
        },
        // Old C: it relies on things the sanitizer stops.
        .flags = &.{ "-DHAVE_CONFIG_H", "-DONIG_STATIC", "-fno-sanitize=undefined", "-w" },
    });
    const header = b.addTranslateC(.{ .root_source_file = src.path(b, "oniguruma.h"), .target = target, .optimize = optimize });
    header.defineCMacro("ONIG_STATIC", "1");
    const module = header.createModule();
    module.linkLibrary(b.addLibrary(.{ .name = "onig", .root_module = lib }));
    return module;
}

/// Every plugins/<id>/plugin.zig is built into the core. A plugin module sees
/// only "helicord" (api/helicord.zig, the header's binding), "devs" and
/// "oniguruma", never the core. The generated module "bundled_plugins" lists them for
/// core/plugins.zig.
fn addBundledPlugins(b: *std.Build, core: *std.Build.Module, helicord_h: *std.Build.Module, oniguruma: *std.Build.Module, test_step: *std.Build.Step) void {
    const io = b.graph.io;
    const binding = b.createModule(.{
        .root_source_file = b.path("api/helicord.zig"),
        .imports = &.{.{ .name = "helicord_h", .module = helicord_h }},
    });
    const devs = b.createModule(.{
        .root_source_file = b.path("plugins/devs.zig"),
        .imports = &.{.{ .name = "helicord", .module = binding }},
    });

    // zig caches what this file set up; a new folder has to undo that.
    b.dependOnDirectoryContents(b.path("plugins"));
    var ids: std.ArrayList([]const u8) = .empty;
    var dir = b.root.root_dir.handle.openDir(io, b.pathJoin(&.{ b.root.sub_path, "plugins" }), .{ .iterate = true }) catch @panic("can't open plugins/");
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch @panic("can't list plugins/")) |entry| {
        if (entry.kind != .directory) continue;
        ids.append(b.allocator, b.dupe(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, ids.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);

    var src: std.ArrayList(u8) = .empty;
    src.appendSlice(b.allocator, "// Generated by build.zig from the folders in plugins/.\n" ++
        "pub const list = [_]struct { id: []const u8, plugin: *const @import(\"helicord\").Plugin }{\n") catch @panic("OOM");
    for (ids.items) |id| src.appendSlice(b.allocator, b.fmt("    .{{ .id = \"{s}\", .plugin = &@import(\"plugin:{s}\").plugin }},\n", .{ id, id })) catch @panic("OOM");
    src.appendSlice(b.allocator, "};\n") catch @panic("OOM");
    const files = b.addWriteFiles();
    const list = b.createModule(.{ .root_source_file = files.add("bundled_plugins.zig", src.items) });
    list.addImport("helicord", binding);
    for (ids.items) |id| {
        const m = b.createModule(.{ .root_source_file = b.path(b.fmt("plugins/{s}/plugin.zig", .{id})) });
        m.addImport("helicord", binding);
        m.addImport("devs", devs);
        m.addImport("oniguruma", oniguruma);
        list.addImport(b.fmt("plugin:{s}", .{id}), m);

        // Its tests run on their own: they need only the API's types.
        const t = b.createModule(.{
            .root_source_file = b.path(b.fmt("plugins/{s}/plugin.zig", .{id})),
            .target = core.resolved_target,
            .optimize = core.optimize,
            .link_libc = true,
        });
        t.addImport("helicord", binding);
        t.addImport("devs", devs);
        t.addImport("oniguruma", oniguruma);
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = id, .root_module = t })).step);
    }
    core.addImport("bundled_plugins", list);
}

/// Every .toml of `folder` (builds/, or builds/linux-x64) becomes an import named "build:<file>" (for @embedFile),
/// and the module "build_files" lists the names. core/builds.zig parses them
/// at compile time, so a broken build file fails the build.
fn addBuildFiles(b: *std.Build, module: *std.Build.Module, folder: std.Build.LazyPath) void {
    const io = b.graph.io;
    b.dependOnDirectoryContents(folder);
    var names: std.ArrayList([]const u8) = .empty;
    var dir = b.root.root_dir.handle.openDir(io, b.pathJoin(&.{ b.root.sub_path, folder.src_path.sub_path }), .{ .iterate = true }) catch @panic("can't open the build files' folder");
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch @panic("can't list the build files")) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
        const name = b.dupe(entry.name);
        names.append(b.allocator, name) catch @panic("OOM");
        module.addAnonymousImport(b.fmt("build:{s}", .{name}), .{ .root_source_file = folder.path(b, name) });
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    const options = b.addOptions();
    options.addOption([]const []const u8, "names", names.items);
    module.addOptions("build_files", options);
}
