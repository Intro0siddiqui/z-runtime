const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const build_shared = b.option(bool, "shared", "Also build a shared library (libz_runtime.so/.dylib/z_runtime_shared.dll)") orelse false;

    const mod = b.addModule("z-runtime", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .pic = true,
        .link_libc = true,
    });

    const c_abi_mod = b.createModule(.{
        .root_source_file = b.path("src/c_abi_root.zig"),
        .target = target,
        .optimize = optimize,
        .pic = true,
        .link_libc = true,
    });

    const static_lib = b.addLibrary(.{
        .linkage = .static,
        .name = "z_runtime",
        .root_module = c_abi_mod,
    });
    static_lib.installHeader(b.path("include/z_runtime.h"), "z_runtime.h");
    b.installArtifact(static_lib);

    if (build_shared) {
        const is_windows = target.result.os.tag == .windows;
        const shared_lib = b.addLibrary(.{
            .linkage = .dynamic,
            .name = if (is_windows) "z_runtime_shared" else "z_runtime",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/c_abi_root.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .link_libc = true,
            }),
        });
        b.installArtifact(shared_lib);
    }

    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    const c_abi_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/c_abi_root.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    const integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/runtime_test.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "z-runtime", .module = mod },
            },
        }),
    });

    const run_unit_tests = b.addRunArtifact(unit_tests);
    const run_c_abi_tests = b.addRunArtifact(c_abi_tests);
    const run_integration_tests = b.addRunArtifact(integration_tests);

    const test_step = b.step("test", "Run z-runtime unit and contract tests");
    test_step.dependOn(&run_unit_tests.step);
    test_step.dependOn(&run_c_abi_tests.step);
    test_step.dependOn(&run_integration_tests.step);

    // Standalone C11 smoke test compiled against include/z_runtime.h and libz_runtime.
    const c_test_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    c_test_mod.addIncludePath(b.path("include"));
    c_test_mod.addCSourceFile(.{
        .file = b.path("tests/c_abi_test.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    const c_test_exe = b.addExecutable(.{
        .name = "c_abi_test",
        .root_module = c_test_mod,
    });
    c_test_exe.root_module.linkLibrary(static_lib);

    const run_c_test = b.addRunArtifact(c_test_exe);
    const c_test_step = b.step("c-test", "Build and run standalone C11 ABI smoke test");
    c_test_step.dependOn(&run_c_test.step);
}
