const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ======= //
    // Library //
    // ======= //
    const module = b.addModule("beelding", .{
        .root_source_file = b.path("src/library/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.linkSystemLibrary("sqlite3", .{});

    // ====== //
    // Daemon //
    // ====== //
    const daemon = b.addExecutable(.{
        .name = "beelding-daemon",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/daemon/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "beelding", .module = module }},
        }),
    });
    b.installArtifact(daemon);

    const run_daemon = b.addRunArtifact(daemon);
    run_daemon.step.dependOn(b.getInstallStep());
    run_daemon.addPassthruArgs();

    const run_daemon_step = b.step("daemon", "Run the daemon");
    run_daemon_step.dependOn(&run_daemon.step);

    // ====== //
    // Signer //
    // ====== //
    const signer = b.addExecutable(.{
        .name = "beelding-signer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/signer/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "beelding", .module = module }},
        }),
    });
    b.installArtifact(signer);

    const run_signer = b.addRunArtifact(signer);
    run_signer.step.dependOn(b.getInstallStep());
    run_signer.addPassthruArgs();

    const run_signer_step = b.step("signer", "Run the signer");
    run_signer_step.dependOn(&run_signer.step);

    // ===== //
    // Tests //
    // ===== //
    const daemon_tests = b.addTest(.{ .root_module = daemon.root_module });
    const run_daemon_tests = b.addRunArtifact(daemon_tests);

    const module_tests = b.addTest(.{ .root_module = module });
    const run_module_tests = b.addRunArtifact(module_tests);

    const signer_tests = b.addTest(.{ .root_module = signer.root_module });
    const run_signer_tests = b.addRunArtifact(signer_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_daemon_tests.step);
    test_step.dependOn(&run_module_tests.step);
    test_step.dependOn(&run_signer_tests.step);
}
