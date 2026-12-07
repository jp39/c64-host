const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // Zig imports the C declarations; only variadic logging needs C code.
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addIncludePath(b.path("vendor/libretro"));
    module.addIncludePath(b.path("vendor/SDL/include"));
    module.addIncludePath(b.path("src"));
    module.addCSourceFile(.{
        .file = b.path("src/log_bridge.c"),
        .flags = &.{"-std=c99"},
    });
    module.addCSourceFile(.{
        .file = b.path("src/modem_process.c"),
        .flags = &.{"-std=c99"},
    });
    module.link_libc = true;
    const exe = b.addExecutable(.{ .name = "c64-host", .root_module = module });
    b.installArtifact(exe);

    // Running and testing share the same imported headers and log adapter.
    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the real-time C64 host").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = module });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run tests without a display or core");
    test_step.dependOn(&run_tests.step);
}
