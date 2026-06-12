const std = @import("std");

const storage = @import("../../storage.zig");

// TODO: when I'm on the ground, figure out if there's a zig stdlib
// wait to do this which integrates natively with the test runner

/////////////
// Framing //
pub const Error = error{} || storage.Error;

pub const TestStatus = enum {
    success,
    failure,
};

pub const TestResult = struct {
    status: TestStatus,
    narration: []const u8,
};

pub const TestCase = struct {
    name: []const u8,
    func: *const fn (*storage.Storage) Error!TestResult,
};

pub const StorageFactory = struct {
    init: *const fn () Error!*storage.Storage,
    deinit: *const fn (*storage.Storage) void,
};

////////////////
// Test Cases //
const CreateDestroy = struct {
    const test_case = TestCase{
        .name = "create_destroy",
        .func = &CreateDestroy.func,
    };

    fn func(_: *storage.Storage) storage.Error!TestResult {
        return TestResult{ .status = .success, .narration = "" };
    }
};

////////////////
// Entrypoint //
pub fn run_full_suite(factory: StorageFactory) !void {
    var success_count: usize = 0;
    var failure_count: usize = 0;
    var error_count: usize = 0;
    const test_cases: []const TestCase = &.{
        CreateDestroy.test_case,
    };
    for (test_cases) |test_case| {
        std.log.info("=== {s} ===", .{test_case.name});
        const impl = factory.init() catch |err| {
            std.log.err("Error in creating test suite: {}", .{err});
            error_count += 1;
            continue;
        };
        defer factory.deinit(impl);

        const test_result = test_case.func(impl) catch |err| {
            std.log.err("Error in test case: {}", .{err});
            error_count += 1;
            continue;
        };
        switch (test_result.status) {
            .success => {
                std.log.info("Success: {s}", .{test_result.narration});
                success_count += 1;
            },
            .failure => {
                std.log.info("Failure: {s}", .{test_result.narration});
                failure_count += 1;
            },
        }
    }
}
