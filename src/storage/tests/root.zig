const std = @import("std");

const Storage = @import("../../Storage.zig");
const UUID = @import("../../UUID.zig");

// TODO: when I'm on the ground, figure out if there's a zig stdlib
// wait to do this which integrates natively with the test runner

// TODO: figure out how to get test output without test runner failure.
// std.debug.print causes the runner to fail (but test suite succeeds)

/////////////
// Framing //
pub const Error = error{} || Storage.Error;

pub const TestStatus = enum {
    success,
    failure,
};

pub const TestResult = struct {
    status: TestStatus,
    narration: []const u8,

    pub fn ok() TestResult {
        return .{ .status = .success, .narration = "" };
    }

    pub fn fail(comptime narration: []const u8) TestResult {
        return .{ .status = .failure, .narration = narration };
    }
};

pub const TestCase = struct {
    name: []const u8,
    func: *const fn (std.mem.Allocator, std.Io, *Storage) Error!TestResult,
};

pub const StorageFactory = struct {
    init: *const fn () Error!*Storage,
    deinit: *const fn (*Storage) void,
};

////////////////
// Test Cases //

const CreateAndDestroyTransaction = struct {
    const test_case = TestCase{
        .name = "create_and_destroy_transaction",
        .func = &func,
    };

    fn func(_: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        var tx = try s.begin(io);
        try tx.rollback(io);
        return TestResult.ok();
    }
};

const GetNonExistent = struct {
    const test_case = TestCase{
        .name = "get_non_existent",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const block = try tx.get(allocator, io, UUID.new(1));
        if (block != null)
            return TestResult.fail("expected null for a block that was never written");

        return TestResult.ok();
    }
};

const GetManyEmpty = struct {
    const test_case = TestCase{
        .name = "get_many_empty",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const blocks = try tx.get_many(allocator, io, &.{});
        defer allocator.free(blocks);

        if (blocks.len != 0)
            return TestResult.fail("expected empty slice when querying zero IDs");

        return TestResult.ok();
    }
};

const GetManyNonExistent = struct {
    const test_case = TestCase{
        .name = "get_many_non_existent",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const ids = [_]UUID{ UUID.new(100), UUID.new(101) };

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const blocks = try tx.get_many(allocator, io, &ids);
        defer {
            for (blocks) |b| b.deinit(allocator);
            allocator.free(blocks);
        }

        if (blocks.len != 0)
            return TestResult.fail("expected empty slice for non-existent IDs");

        return TestResult.ok();
    }
};

const SetAndGetSameTx = struct {
    const test_case = TestCase{
        .name = "set_and_get_same_tx",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const id = UUID.new(10);
        const contents = "hello, world";

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        try tx.set(io, .{ .id = id, .contents = contents, .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });

        const block = try tx.get(allocator, io, id) orelse
            return TestResult.fail("block not found after set within same transaction");
        defer block.deinit(allocator);

        if (!block.id.eql(id))
            return TestResult.fail("returned block has wrong ID");
        if (!std.mem.eql(u8, block.contents, contents))
            return TestResult.fail("returned block has wrong contents");

        return TestResult.ok();
    }
};

const SetManyAndGetManySameTx = struct {
    const test_case = TestCase{
        .name = "set_many_and_get_many_same_tx",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const blocks_to_write = [_]Storage.Block{
            .{ .id = UUID.new(20), .contents = "block A", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 },
            .{ .id = UUID.new(21), .contents = "block B", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 },
            .{ .id = UUID.new(22), .contents = "block C", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 },
        };

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        try tx.set_many(io, &blocks_to_write);

        const ids = [_]UUID{
            blocks_to_write[0].id,
            blocks_to_write[1].id,
            blocks_to_write[2].id,
        };
        const returned = try tx.get_many(allocator, io, &ids);
        defer {
            for (returned) |b| b.deinit(allocator);
            allocator.free(returned);
        }

        if (returned.len != blocks_to_write.len)
            return TestResult.fail("get_many returned wrong number of blocks");

        for (blocks_to_write) |expected| {
            var found = false;
            for (returned) |b| {
                if (b.id.eql(expected.id)) {
                    if (!std.mem.eql(u8, b.contents, expected.contents))
                        return TestResult.fail("block contents mismatch in get_many result");
                    found = true;
                    break;
                }
            }
            if (!found)
                return TestResult.fail("expected block not present in get_many result");
        }

        return TestResult.ok();
    }
};

const CommitPersists = struct {
    const test_case = TestCase{
        .name = "commit_persists",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const id = UUID.new(30);
        const contents = "persistent";

        {
            var tx = try s.begin(io);
            errdefer tx.rollback(io) catch {};
            try tx.set(io, .{ .id = id, .contents = contents, .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
            try tx.commit(io);
        }

        var tx2 = try s.begin(io);
        defer tx2.rollback(io) catch {};

        const block = try tx2.get(allocator, io, id) orelse
            return TestResult.fail("committed block not visible in new transaction");
        defer block.deinit(allocator);

        if (!std.mem.eql(u8, block.contents, contents))
            return TestResult.fail("committed block has wrong contents in new transaction");

        return TestResult.ok();
    }
};

const RollbackDiscards = struct {
    const test_case = TestCase{
        .name = "rollback_discards",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const id = UUID.new(40);
        const contents = "ephemeral";

        {
            var tx = try s.begin(io);
            try tx.set(io, .{ .id = id, .contents = contents, .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
            try tx.rollback(io);
        }

        var tx2 = try s.begin(io);
        defer tx2.rollback(io) catch {};

        const block = try tx2.get(allocator, io, id);
        if (block) |b| {
            b.deinit(allocator);
            return TestResult.fail("rolled-back block is visible in new transaction");
        }

        return TestResult.ok();
    }
};

const OverwriteBlock = struct {
    const test_case = TestCase{
        .name = "overwrite_block",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const id = UUID.new(50);

        {
            var tx = try s.begin(io);
            errdefer tx.rollback(io) catch {};
            try tx.set(io, .{ .id = id, .contents = "v1", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
            try tx.commit(io);
        }

        {
            var tx = try s.begin(io);
            errdefer tx.rollback(io) catch {};
            try tx.set(io, .{ .id = id, .contents = "v2", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
            try tx.commit(io);
        }

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const block = try tx.get(allocator, io, id) orelse
            return TestResult.fail("block not found after overwrite");
        defer block.deinit(allocator);

        if (!std.mem.eql(u8, block.contents, "v2"))
            return TestResult.fail("block contents not updated after overwrite");

        return TestResult.ok();
    }
};

const GetManyPartial = struct {
    const test_case = TestCase{
        .name = "get_many_partial",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const existing_id = UUID.new(60);
        const missing_id = UUID.new(61);

        {
            var tx = try s.begin(io);
            errdefer tx.rollback(io) catch {};
            try tx.set(io, .{ .id = existing_id, .contents = "exists", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
            try tx.commit(io);
        }

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const ids = [_]UUID{ existing_id, missing_id };
        const blocks = try tx.get_many(allocator, io, &ids);
        defer {
            for (blocks) |b| b.deinit(allocator);
            allocator.free(blocks);
        }

        if (blocks.len != 1)
            return TestResult.fail("expected exactly one block for partially-existing ID set");
        if (!blocks[0].id.eql(existing_id))
            return TestResult.fail("wrong block returned in partial get_many");

        return TestResult.ok();
    }
};

const SetManyCommitPersists = struct {
    const test_case = TestCase{
        .name = "set_many_commit_persists",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const blocks_to_write = [_]Storage.Block{
            .{ .id = UUID.new(70), .contents = "X", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 },
            .{ .id = UUID.new(71), .contents = "Y", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 },
        };

        {
            var tx = try s.begin(io);
            errdefer tx.rollback(io) catch {};
            try tx.set_many(io, &blocks_to_write);
            try tx.commit(io);
        }

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const ids = [_]UUID{ blocks_to_write[0].id, blocks_to_write[1].id };
        const returned = try tx.get_many(allocator, io, &ids);
        defer {
            for (returned) |b| b.deinit(allocator);
            allocator.free(returned);
        }

        if (returned.len != blocks_to_write.len)
            return TestResult.fail("not all set_many blocks visible after commit");

        return TestResult.ok();
    }
};

const ConcurrentTxIsolation = struct {
    const test_case = TestCase{
        .name = "concurrent_tx_isolation",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const id_a = UUID.new(90);
        const id_b = UUID.new(91);

        var tx1 = try s.begin(io);
        defer tx1.rollback(io) catch {};

        var tx2 = try s.begin(io);
        defer tx2.rollback(io) catch {};

        try tx1.set(io, .{ .id = id_a, .contents = "from tx1", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
        try tx2.set(io, .{ .id = id_b, .contents = "from tx2", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });

        // Neither transaction should see the other's uncommitted write.
        const seen_by_tx1 = try tx1.get(allocator, io, id_b);
        if (seen_by_tx1) |b| {
            b.deinit(allocator);
            return TestResult.fail("tx1 saw tx2's uncommitted write");
        }

        const seen_by_tx2 = try tx2.get(allocator, io, id_a);
        if (seen_by_tx2) |b| {
            b.deinit(allocator);
            return TestResult.fail("tx2 saw tx1's uncommitted write");
        }

        return TestResult.ok();
    }
};

const EmptyContents = struct {
    const test_case = TestCase{
        .name = "empty_contents",
        .func = &func,
    };

    fn func(allocator: std.mem.Allocator, io: std.Io, s: *Storage) Error!TestResult {
        const id = UUID.new(80);

        {
            var tx = try s.begin(io);
            errdefer tx.rollback(io) catch {};
            try tx.set(io, .{ .id = id, .contents = "", .modified_at = .{ .nanoseconds = 0 }, .node_modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0 });
            try tx.commit(io);
        }

        var tx = try s.begin(io);
        defer tx.rollback(io) catch {};

        const block = try tx.get(allocator, io, id) orelse
            return TestResult.fail("block with empty contents not found after commit");
        defer block.deinit(allocator);

        if (block.contents.len != 0)
            return TestResult.fail("expected empty contents");

        return TestResult.ok();
    }
};

////////////////
// Entrypoint //
pub fn run_full_suite(allocator: std.mem.Allocator, io: std.Io, factory: StorageFactory) !void {
    var success_count: usize = 0;
    var failure_count: usize = 0;
    var error_count: usize = 0;

    const test_cases: []const TestCase = &.{
        CreateAndDestroyTransaction.test_case,
        GetNonExistent.test_case,
        GetManyEmpty.test_case,
        GetManyNonExistent.test_case,
        SetAndGetSameTx.test_case,
        SetManyAndGetManySameTx.test_case,
        CommitPersists.test_case,
        RollbackDiscards.test_case,
        OverwriteBlock.test_case,
        GetManyPartial.test_case,
        SetManyCommitPersists.test_case,
        EmptyContents.test_case,
        ConcurrentTxIsolation.test_case,
    };

    for (1.., test_cases) |i, test_case| {
        std.log.info("=== {s} ===", .{test_case.name});

        const impl = factory.init() catch |err| {
            std.log.info("ERR (SETUP): {}", .{err});
            error_count += 1;
            continue;
        };
        defer factory.deinit(impl);

        const result = test_case.func(allocator, io, impl) catch |err| {
            std.log.info("ERR (TEST): {}", .{err});
            error_count += 1;
            continue;
        };

        switch (result.status) {
            .success => {
                std.log.info("PASS", .{});
                success_count += 1;
            },
            .failure => {
                std.log.info("FAIL: {s}", .{result.narration});
                failure_count += 1;
            },
        }

        if (i != test_cases.len) {
            std.log.info("", .{});
        }
    }

    std.log.info("results: {d} passed, {d} failed, {d} errored", .{
        success_count,
        failure_count,
        error_count,
    });
    if (error_count > 0 or failure_count > 0) {
        return error.MemoryTestFailed;
    }
}
