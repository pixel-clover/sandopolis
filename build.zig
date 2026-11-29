const std = @import("std");

const CpuDeps = struct {
    rocket68: std.Build.LazyPath,
    jgz80: *std.Build.Dependency,
};

fn sourceDependency(comptime name: []const u8) std.Build.LazyPath {
    // shortcut: Zig 0.17 dependency-map access, replace with b.dependency when Rocket 68 fixes its package metadata checks.
    const dependencies = @import("root").dependencies;
    inline for (dependencies.root_deps) |dep| {
        if (comptime std.mem.eql(u8, dep[0], name)) {
            return .{ .cwd_relative = @field(dependencies.packages, dep[1]).build_root };
        }
    }
    @compileError("missing source dependency: " ++ name);
}

fn addCpuHeaders(module: *std.Build.Module, b: *std.Build, deps: CpuDeps) void {
    const bridge = b.addTranslateC(.{
        .root_source_file = b.path("src/cpu/jgz80_bridge.h"),
        .target = module.resolved_target.?,
        .optimize = module.optimize.?,
        .link_libc = true,
    });
    module.addImport("jgz80_bridge", bridge.createModule());

    const rocket = b.addTranslateC(.{
        .root_source_file = deps.rocket68.path(b, "include/disasm.h"),
        .target = module.resolved_target.?,
        .optimize = module.optimize.?,
        .link_libc = true,
    });
    rocket.addIncludePath(deps.rocket68.path(b, "include"));
    rocket.addIncludePath(deps.rocket68.path(b, "src/m68k"));
    if (module.resolved_target.?.result.cpu.arch == .wasm32) {
        rocket.addIncludePath(b.path("src/wasm_compat"));
    }
    module.addImport("rocket68_headers", rocket.createModule());
    const libchdr = b.dependency("libchdr", .{});
    const headers = b.addTranslateC(.{
        .root_source_file = libchdr.path("include/libchdr/cdrom.h"),
        .target = module.resolved_target.?,
        .optimize = module.optimize.?,
        .link_libc = true,
    });
    module.addImport("libchdr", headers.createModule());
}

fn createTestingApiModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    deps: CpuDeps,
) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path("src/testing_root.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addIncludePath(deps.rocket68.path(b, "include"));
    module.addIncludePath(deps.rocket68.path(b, "src/m68k"));
    module.addIncludePath(deps.jgz80.path("."));
    module.addIncludePath(b.path("src/cpu"));
    addCpuHeaders(module, b, deps);
    return module;
}

fn createSandopolisApiModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    deps: CpuDeps,
) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path("src/api.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addIncludePath(deps.rocket68.path(b, "include"));
    module.addIncludePath(deps.rocket68.path(b, "src/m68k"));
    module.addIncludePath(deps.jgz80.path("."));
    module.addIncludePath(b.path("src/cpu"));
    addCpuHeaders(module, b, deps);
    return module;
}

fn addExternalCpuCores(step: *std.Build.Step.Compile, b: *std.Build, deps: CpuDeps) void {
    addCpuIncludePaths(step, b, deps);
    addCpuHeaders(step.root_module, b, deps);
    const libchdr = b.dependency("libchdr", .{});
    step.root_module.addCSourceFiles(.{
        .root = libchdr.path("."),
        .files = &.{ "unity.c", "src/libchdr_codec_avhuff.c" },
        .flags = &.{"-std=gnu11"},
    });
    for ([_][]const u8{ "include", "deps/lzma-26.02/include", "deps/miniz-3.1.2", "deps/zstd-1.5.7" }) |path| {
        step.root_module.addIncludePath(libchdr.path(path));
    }

    step.root_module.addCSourceFiles(.{
        .root = deps.rocket68.path(b, "."),
        .files = &.{
            "src/m68k/m68k.c",
            "src/m68k/ops_arith.c",
            "src/m68k/ops_bit.c",
            "src/m68k/ops_control.c",
            "src/disasm.c",
            "src/m68k/ops_logic.c",
            "src/m68k/ops_move.c",
        },
        .flags = &.{"-std=c11"},
    });
    step.root_module.addCSourceFiles(.{
        .root = deps.jgz80.path("."),
        .files = &.{
            "z80.c",
        },
        .flags = &.{"-std=c11"},
    });
    step.root_module.addCSourceFiles(.{
        .files = &.{"src/cpu/jgz80_bridge.c"},
        .flags = &.{"-std=c11"},
    });
    step.root_module.link_libc = true;
}

fn addCpuIncludePaths(step: *std.Build.Step.Compile, b: *std.Build, deps: CpuDeps) void {
    step.root_module.addIncludePath(deps.rocket68.path(b, "include"));
    step.root_module.addIncludePath(deps.rocket68.path(b, "src/m68k"));
    step.root_module.addIncludePath(deps.jgz80.path("."));
    step.root_module.addIncludePath(b.path("src/cpu"));
}

fn pathExists(b: *std.Build, relative_path: []const u8) bool {
    b.graph.poisonCache();
    _ = b.root.statFile(b.graph.io, relative_path) catch return false;
    return true;
}

fn runOrDefault(b: *std.Build, argv: []const []const u8, default_value: []const u8) []const u8 {
    if (!std.process.can_spawn) return default_value;

    var code: u8 = 0;
    return b.runAllowFail(argv, &code, .ignore) catch default_value;
}

fn addStbTruetype(step: *std.Build.Step.Compile, b: *std.Build) void {
    const font = b.addTranslateC(.{
        .root_source_file = b.path("src/frontend/fonts/stb_truetype.h"),
        .target = step.root_module.resolved_target.?,
        .optimize = step.root_module.optimize.?,
        .link_libc = true,
    });
    step.root_module.addImport("stb_truetype", font.createModule());
    step.root_module.addCSourceFiles(.{
        .files = &.{"src/frontend/fonts/stb_impl.c"},
        .flags = &.{"-std=c99"},
    });
    step.root_module.addIncludePath(b.path("src/frontend/fonts"));
}

fn addLibretroHeaders(step: *std.Build.Step.Compile, b: *std.Build) void {
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("external/libretro/libretro.h"),
        .target = step.root_module.resolved_target.?,
        .optimize = step.root_module.optimize.?,
        .link_libc = true,
    });
    step.root_module.addImport("libretro_headers", headers.createModule());
}

fn linkSdl3(step: *std.Build.Step.Compile, sdl3_lib: *std.Build.Step.Compile) void {
    step.root_module.linkLibrary(sdl3_lib);
    step.root_module.link_libc = true;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const regression_optimize =
        b.option(std.builtin.OptimizeMode, "regression-optimize", "Optimize mode for regression tests") orelse .safe;
    const version = @import("build.zig.zon").version;

    const zsdl3_module = b.createModule(.{
        // Upstream zsdl's build script still uses getInstallPath, removed in Zig 0.17.
        .root_source_file = b.path("external/zsdl3/sdl3.zig"),
    });
    const chilli = b.dependency("chilli", .{});
    const minish = b.dependency("minish", .{});
    const sdl3_dep = b.dependency("sdl3", .{
        .target = target,
        .optimize = optimize,
    });
    const sdl3_lib = sdl3_dep.artifact("SDL3");
    const cpu_deps: CpuDeps = .{
        .rocket68 = sourceDependency("rocket68"),
        .jgz80 = b.dependency("jgz80", .{}),
    };
    const sandopolis_api = createSandopolisApiModule(b, target, optimize, cpu_deps);
    const regression_api = createSandopolisApiModule(b, target, regression_optimize, cpu_deps);
    const testing_api = createTestingApiModule(b, target, optimize, cpu_deps);
    const compare_ym_available = pathExists(b, "external/Nuked-OPN2/ym3438.c");

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);
    build_options.addOption(bool, "tagged_release", b.option(bool, "tagged-release", "Use a version-only desktop title for a tagged release") orelse false);

    // Allow CI to provide authoritative metadata explicitly. Fall back to
    // local command discovery for developer builds.
    const git_branch = b.option([]const u8, "git-branch", "Git branch name for build metadata") orelse
        runOrDefault(b, &.{ "git", "rev-parse", "--abbrev-ref", "HEAD" }, "unknown");
    build_options.addOption([]const u8, "git_branch", std.mem.trim(u8, git_branch, "\n\r "));

    const git_hash = b.option([]const u8, "git-hash", "Short Git commit hash for build metadata") orelse
        runOrDefault(b, &.{ "git", "rev-parse", "--short=5", "HEAD" }, "unknown");
    build_options.addOption([]const u8, "git_hash", std.mem.trim(u8, git_hash, "\n\r "));

    const build_time = b.option([]const u8, "build-time", "Build timestamp for build metadata") orelse
        runOrDefault(b, &.{ "date", "-u", "+%Y-%m-%d %H:%M UTC" }, "unknown");
    build_options.addOption([]const u8, "build_time", std.mem.trim(u8, build_time, "\n\r "));

    // Create the executable
    const exe = b.addExecutable(.{
        .name = "sandopolis",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsdl3", .module = zsdl3_module },
                .{ .name = "chilli", .module = chilli.module("chilli") },
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });
    addExternalCpuCores(exe, b, cpu_deps);
    linkSdl3(exe, sdl3_lib);
    // Match the test targets: SystemMachine values exceed the platform's
    // default main-thread stack during Sega CD construction.
    exe.stack_size = 64 * 1024 * 1024;

    addStbTruetype(exe, b);

    b.installArtifact(exe);
    const notices = b.path("docs/assets/licenses/THIRD-PARTY-LICENSES.txt");
    const install_notices = b.addInstallFileWithDir(notices, .prefix, "share/sandopolis/THIRD-PARTY-LICENSES.txt");
    b.getInstallStep().dependOn(&install_notices.step);

    // Run step
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Check step
    const exe_check = b.addExecutable(.{
        .name = "sandopolis",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsdl3", .module = zsdl3_module },
                .{ .name = "chilli", .module = chilli.module("chilli") },
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });
    addExternalCpuCores(exe_check, b, cpu_deps);
    linkSdl3(exe_check, sdl3_lib);
    addStbTruetype(exe_check, b);

    const check = b.step("check", "Check if sandopolis compiles");
    check.dependOn(&exe_check.step);

    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/unit_test_root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsdl3", .module = zsdl3_module },
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });
    addExternalCpuCores(unit_tests, b, cpu_deps);
    linkSdl3(unit_tests, sdl3_lib);
    // Debug-mode by-value Machine moves need more than the default 8 MB
    // main-thread stack (see the matching setting on every test target).
    unit_tests.stack_size = 64 * 1024 * 1024;

    const unit_run = b.addRunArtifact(unit_tests);
    const unit_step = b.step("test-unit", "Run unit tests");
    unit_step.dependOn(&unit_run.step);

    const frontend_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsdl3", .module = zsdl3_module },
                .{ .name = "chilli", .module = chilli.module("chilli") },
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });
    addExternalCpuCores(frontend_tests, b, cpu_deps);
    linkSdl3(frontend_tests, sdl3_lib);
    addStbTruetype(frontend_tests, b);
    // Debug-mode by-value Machine moves need more than the default 8 MB
    // main-thread stack; without this the test binary segfaults under the
    // default ulimit.
    frontend_tests.stack_size = 64 * 1024 * 1024;
    const frontend_run = b.addRunArtifact(frontend_tests);
    const frontend_step = b.step("test-frontend", "Run frontend helper tests");
    frontend_step.dependOn(&frontend_run.step);

    const integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/integration_tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_src", .module = sandopolis_api },
            },
        }),
    });
    addExternalCpuCores(integration_tests, b, cpu_deps);
    integration_tests.stack_size = 64 * 1024 * 1024;

    const integration_run = b.addRunArtifact(integration_tests);
    const integration_step = b.step("test-integration", "Run integration tests");
    integration_step.dependOn(&integration_run.step);

    const regression_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/regression_tests.zig"),
            .target = target,
            .optimize = regression_optimize,
            .imports = &.{
                .{ .name = "sandopolis_src", .module = regression_api },
            },
        }),
    });
    addExternalCpuCores(regression_tests, b, cpu_deps);
    regression_tests.stack_size = 64 * 1024 * 1024;

    const regression_run = b.addRunArtifact(regression_tests);
    const regression_step = b.step("test-regression", "Run regression tests");
    regression_step.dependOn(&regression_run.step);

    const property_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/property_tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_src", .module = sandopolis_api },
                .{ .name = "minish", .module = minish.module("minish") },
            },
        }),
    });
    addExternalCpuCores(property_tests, b, cpu_deps);
    property_tests.stack_size = 64 * 1024 * 1024;
    const property_run = b.addRunArtifact(property_tests);
    const property_step = b.step("test-property", "Run property-based tests");
    property_step.dependOn(&property_run.step);

    const compare_ym = b.addExecutable(.{
        .name = "compare-ym",
        .root_module = b.createModule(.{
            .root_source_file = if (compare_ym_available)
                b.path("tools/compare_ym.zig")
            else
                b.path("tools/compare_ym_unavailable.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(compare_ym, b, cpu_deps);
    if (compare_ym_available) {
        const ym_headers = b.addTranslateC(.{
            .root_source_file = b.path("external/Nuked-OPN2/ym3438.h"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        compare_ym.root_module.addImport("ym3438", ym_headers.createModule());
        compare_ym.root_module.addIncludePath(b.path("external/Nuked-OPN2"));
        compare_ym.root_module.addCSourceFiles(.{
            .root = b.path("external/Nuked-OPN2"),
            .files = &.{"ym3438.c"},
            .flags = &.{"-std=c11"},
        });
        compare_ym.root_module.link_libc = true;
    }
    const compare_ym_run = b.addRunArtifact(compare_ym);
    compare_ym_run.addPassthruArgs();
    const compare_ym_step = b.step("compare-ym", "Compare raw YM output against external/Nuked-OPN2");
    compare_ym_step.dependOn(&compare_ym_run.step);

    const dump_audio = b.addExecutable(.{
        .name = "dump-audio",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/dump_audio.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(dump_audio, b, cpu_deps);
    addLibretroHeaders(dump_audio, b);
    dump_audio.root_module.addIncludePath(b.path("external/libretro"));
    dump_audio.root_module.link_libc = true;
    const dump_audio_run = b.addRunArtifact(dump_audio);
    dump_audio_run.addPassthruArgs();
    const dump_audio_step = b.step("dump-audio", "Dump headless audio to WAV using Sandopolis or a reference libretro core");
    dump_audio_step.dependOn(&dump_audio_run.step);

    const trace_diff = b.addExecutable(.{
        .name = "trace-diff",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/trace_diff.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(trace_diff, b, cpu_deps);
    addLibretroHeaders(trace_diff, b);
    trace_diff.root_module.addIncludePath(b.path("external/libretro"));
    trace_diff.root_module.link_libc = true;
    const trace_diff_run = b.addRunArtifact(trace_diff);
    trace_diff_run.addPassthruArgs();
    const trace_diff_step = b.step("trace-diff", "Differential test vs Genesis Plus GX: report first 68K-RAM divergence");
    trace_diff_step.dependOn(&trace_diff_run.step);

    const stall_diff = b.addExecutable(.{
        .name = "stall-diff",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/stall_diff.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(stall_diff, b, cpu_deps);
    addLibretroHeaders(stall_diff, b);
    stall_diff.root_module.addIncludePath(b.path("external/libretro"));
    stall_diff.root_module.link_libc = true;
    const stall_diff_run = b.addRunArtifact(stall_diff);
    stall_diff_run.addPassthruArgs();
    const stall_diff_step = b.step("stall-diff", "Compare per-mechanism 68K stall accounting vs instrumented Genesis Plus GX");
    stall_diff_step.dependOn(&stall_diff_run.step);

    const dump_frames = b.addExecutable(.{
        .name = "dump-frames",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/dump_frames.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(dump_frames, b, cpu_deps);
    addLibretroHeaders(dump_frames, b);
    dump_frames.root_module.addIncludePath(b.path("external/libretro"));
    dump_frames.root_module.link_libc = true;
    const dump_frames_run = b.addRunArtifact(dump_frames);
    dump_frames_run.addPassthruArgs();
    const dump_frames_step = b.step("dump-frames", "Capture Sandopolis + Genesis Plus GX framebuffers at a frame as PPMs");
    dump_frames_step.dependOn(&dump_frames_run.step);

    const vram_diff = b.addExecutable(.{
        .name = "vram-diff",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/vram_diff.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(vram_diff, b, cpu_deps);
    addLibretroHeaders(vram_diff, b);
    vram_diff.root_module.addIncludePath(b.path("external/libretro"));
    vram_diff.root_module.link_libc = true;
    const vram_diff_run = b.addRunArtifact(vram_diff);
    vram_diff_run.addPassthruArgs();
    const vram_diff_step = b.step("vram-diff", "Compare Sandopolis vs Genesis Plus GX VRAM byte-for-byte at a frame");
    vram_diff_step.dependOn(&vram_diff_run.step);

    const trace_sound_boot = b.addExecutable(.{
        .name = "trace-sound-boot",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/trace_sound_boot.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(trace_sound_boot, b, cpu_deps);
    const trace_sound_boot_run = b.addRunArtifact(trace_sound_boot);
    trace_sound_boot_run.addPassthruArgs();
    const trace_sound_boot_step = b.step("trace-sound-boot", "Trace M68K writes to the sound CPU bring-up regions");
    trace_sound_boot_step.dependOn(&trace_sound_boot_run.step);

    const trace_m68k_failure = b.addExecutable(.{
        .name = "trace-m68k-failure",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/trace_m68k_failure.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(trace_m68k_failure, b, cpu_deps);
    const trace_m68k_failure_run = b.addRunArtifact(trace_m68k_failure);
    trace_m68k_failure_run.addPassthruArgs();
    const trace_m68k_failure_step = b.step("trace-m68k-failure", "Trace the last M68K instructions before a bad CPU state");
    trace_m68k_failure_step.dependOn(&trace_m68k_failure_run.step);

    const trace_irq_storm = b.addExecutable(.{
        .name = "trace-irq-storm",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/trace_irq_storm.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(trace_irq_storm, b, cpu_deps);
    const trace_irq_storm_run = b.addRunArtifact(trace_irq_storm);
    trace_irq_storm_run.addPassthruArgs();
    const trace_irq_storm_step = b.step("trace-irq-storm", "Per-ROM progress/storm diagnostic (--derail locates a crash)");
    trace_irq_storm_step.dependOn(&trace_irq_storm_run.step);

    const trace_ym_writes = b.addExecutable(.{
        .name = "trace-ym-writes",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/trace_ym_writes.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(trace_ym_writes, b, cpu_deps);
    addLibretroHeaders(trace_ym_writes, b);
    trace_ym_writes.root_module.addIncludePath(b.path("external/libretro"));
    trace_ym_writes.root_module.link_libc = true;
    const trace_ym_writes_run = b.addRunArtifact(trace_ym_writes);
    trace_ym_writes_run.addPassthruArgs();
    const trace_ym_writes_step = b.step("trace-ym-writes", "Dump decoded YM register writes from Sandopolis or a reference libretro core");
    trace_ym_writes_step.dependOn(&trace_ym_writes_run.step);

    const trace_z80_audio_ops = b.addExecutable(.{
        .name = "trace-z80-audio-ops",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/trace_z80_audio_ops.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sandopolis_testing", .module = testing_api },
            },
        }),
    });
    addExternalCpuCores(trace_z80_audio_ops, b, cpu_deps);
    const trace_z80_audio_ops_run = b.addRunArtifact(trace_z80_audio_ops);
    trace_z80_audio_ops_run.addPassthruArgs();
    const trace_z80_audio_ops_step = b.step("trace-z80-audio-ops", "Dump raw Z80 audio-mapped writes from Sandopolis");
    trace_z80_audio_ops_step.dependOn(&trace_z80_audio_ops_run.step);

    const docs_module = b.createModule(.{
        .root_source_file = b.path("src/api.zig"),
        .target = target,
        .optimize = optimize,
    });
    const docs_obj = b.addObject(.{
        .name = "sandopolis_docs",
        .root_module = docs_module,
    });
    addCpuIncludePaths(docs_obj, b, cpu_deps);
    addCpuHeaders(docs_module, b, cpu_deps);
    const install_docs = b.addInstallDirectory(.{
        .source_dir = docs_obj.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs/api",
    });
    const docs_step = b.step("docs", "Generate API documentation");
    docs_step.dependOn(&install_docs.step);

    const test_step_all = b.step("test", "Run unit, frontend, integration, regression, and property-based tests");
    test_step_all.dependOn(&unit_run.step);
    test_step_all.dependOn(&frontend_run.step);
    test_step_all.dependOn(&integration_run.step);
    test_step_all.dependOn(&regression_run.step);
    test_step_all.dependOn(&property_run.step);

    // WebAssembly build for browser deployment
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .wasi,
    });
    const wasm_exe = b.addExecutable(.{
        .name = "sandopolis",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasm.zig"),
            .target = wasm_target,
            .optimize = .fast,
            .imports = &.{
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });
    wasm_exe.entry = .disabled;
    wasm_exe.root_module.addIncludePath(b.path("src/wasm_compat"));
    wasm_exe.rdynamic = true;
    addExternalCpuCores(wasm_exe, b, cpu_deps);
    wasm_exe.root_module.addCSourceFiles(.{
        .files = &.{"src/wasm_stubs.c"},
        .flags = &.{"-std=c11"},
    });
    const wasm_install = b.addInstallArtifact(wasm_exe, .{
        .dest_dir = .{ .override = .{ .custom = "web" } },
        .dest_sub_path = "sandopolis.wasm",
    });
    const wasm_step = b.step("wasm", "Build WebAssembly module for browser deployment");
    wasm_step.dependOn(&wasm_install.step);
    const wasm_notices = b.addInstallFileWithDir(notices, .{ .custom = "web" }, "THIRD-PARTY-LICENSES.txt");
    wasm_step.dependOn(&wasm_notices.step);

    // Libretro core (shared library)
    const libretro_lib = b.addLibrary(.{
        .name = "sandopolis_libretro",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/libretro.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });
    addExternalCpuCores(libretro_lib, b, cpu_deps);
    const libretro_install = b.addInstallArtifact(libretro_lib, .{});
    const libretro_step = b.step("libretro", "Build Libretro core shared library");
    libretro_step.dependOn(&libretro_install.step);
    libretro_step.dependOn(&install_notices.step);
}
