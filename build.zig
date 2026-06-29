const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "beelding",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_exe_tests.step);

    const check_step = b.step("check", "Type-check all source files");
    add_check_step(b, check_step, target, optimize) catch @panic("Failed to build check step");
}

fn add_check_step(
    b: *std.Build,
    check_step: *std.Build.Step,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) !void {
    var src_dir = try b.build_root.handle.openDir(
        b.graph.io,
        "src",
        .{ .iterate = true },
    );
    defer src_dir.close(b.graph.io);

    var check_all = try src_dir.createFile(b.graph.io, "_check_all.zig", .{});
    defer check_all.close(b.graph.io);

    var write_buf: [8192]u8 = undefined;
    var writer = check_all.writer(b.graph.io, &write_buf);

    var walker = try src_dir.walk(b.allocator);
    defer walker.deinit();

    try writer.interface.writeAll("comptime {\n");
    while (try walker.next(b.graph.io)) |entry| {
        if (entry.kind != .file or
            !std.mem.endsWith(u8, entry.basename, ".zig") or
            std.mem.eql(u8, entry.basename, "_check_all.zig"))
        {
            continue;
        }
        try writer.interface.print("    _ = @import(\"{s}\");\n", .{entry.path});
    }
    try writer.interface.writeAll("}\n");
    try writer.interface.flush();

    const obj = b.addObject(.{
        .name = "check_all",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/_check_all.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    check_step.dependOn(&obj.step);
}
