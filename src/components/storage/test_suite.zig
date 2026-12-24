const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const Storage = @import("../../interfaces/Storage.zig");
const UUID = @import("../../UUID.zig");

pub const Harness = struct {
    vtable: *const VTable,
    is_persistent: bool,

    pub const VTable = struct {
        open: *const fn (h: *Harness, allocator: std.mem.Allocator, io: Io, indexes: []const Storage.Index) anyerror!*Storage,
        close: *const fn (h: *Harness, io: Io) void,
        reset: *const fn (h: *Harness, io: Io) anyerror!void,
    };
};

pub fn run(allocator: std.mem.Allocator, io: Io, harness: *Harness) !void {
    var failures: usize = 0;
    inline for (@typeInfo(cases).@"struct".decls) |decl| {
        try run_case(allocator, io, harness, decl.name, @field(cases, decl.name), &failures);
    }
    if (harness.is_persistent) {
        inline for (@typeInfo(persistent_cases).@"struct".decls) |decl| {
            try run_case(allocator, io, harness, decl.name, @field(persistent_cases, decl.name), &failures);
        }
    }
    if (failures > 0) {
        return error.StorageTestSuiteFailed;
    }
}

fn run_case(
    allocator: std.mem.Allocator,
    io: Io,
    harness: *Harness,
    name: []const u8,
    case: Case,
    failures: *usize,
) !void {
    const Outcome = union(enum) {
        finished: anyerror!void,
        expired: Io.Cancelable!void,
    };
    var outcomes: [2]Outcome = undefined;
    var race = Io.Select(Outcome).init(io, &outcomes);
    defer race.cancelDiscard();

    try race.concurrent(.finished, execute, .{ allocator, io, harness, case });
    try race.concurrent(.expired, Io.sleep, .{ io, .fromSeconds(10), .awake });
    switch (try race.await()) {
        .finished => |result| result catch |err| {
            std.debug.print("storage test suite: {s} failed: {}\n", .{ name, err });
            failures.* += 1;
        },
        .expired => |result| {
            try result;
            std.debug.panic("storage test suite: {s} timed out", .{name});
        },
    }
}

fn execute(allocator: std.mem.Allocator, io: Io, harness: *Harness, case: Case) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    try harness.vtable.reset(harness, io);
    var fixture = Fixture{
        .allocator = allocator,
        .arena = arena.allocator(),
        .harness = harness,
        .io = io,
        .storage = try harness.vtable.open(harness, allocator, io, &.{ BY_DATE, BY_CONTENTS }),
    };
    defer if (fixture.is_open) harness.vtable.close(harness, io);
    case(&fixture) catch |err| {
        if (@errorReturnTrace()) |trace| {
            std.debug.dumpErrorReturnTrace(trace);
        }
        return err;
    };
}

const BY_DATE = Storage.Index{ .name = "by_date", .version = 1, .kind = "transaction", .key = date_key };
const BY_CONTENTS = Storage.Index{ .name = "by_contents", .version = 1, .kind = "transaction", .key = contents_key };

fn date_key(allocator: std.mem.Allocator, block: *const Storage.Block) Storage.Error!?[]const u8 {
    const contents = block.contents.?;
    const end = std.mem.indexOfScalar(u8, contents, '|') orelse return null;
    return try allocator.dupe(u8, contents[0..end]);
}

fn contents_key(allocator: std.mem.Allocator, block: *const Storage.Block) Storage.Error!?[]const u8 {
    _ = allocator;
    return block.contents.?;
}

const Case = *const fn (f: *Fixture) anyerror!void;

const Fixture = struct {
    allocator: std.mem.Allocator,
    arena: std.mem.Allocator,
    harness: *Harness,
    io: Io,
    is_open: bool = true,
    storage: *Storage,

    fn reopen(self: *Fixture, indexes: []const Storage.Index) !void {
        self.harness.vtable.close(self.harness, self.io);
        self.is_open = false;
        self.storage = try self.harness.vtable.open(self.harness, self.allocator, self.io, indexes);
        self.is_open = true;
    }

    fn set(self: *Fixture, blocks: []const Storage.Block) !void {
        const transaction = try self.storage.begin(self.io, .write);
        defer transaction.deinit(self.io);
        try transaction.set(self.io, blocks);
        try transaction.commit(self.io);
    }

    fn set_local(self: *Fixture, key: []const u8, value: []const u8) !void {
        const transaction = try self.storage.begin(self.io, .write);
        defer transaction.deinit(self.io);
        try transaction.set_local(self.io, key, value);
        try transaction.commit(self.io);
    }

    fn get(self: *Fixture, id: u128) !?Storage.Entry {
        const transaction = try self.storage.begin(self.io, .read);
        defer transaction.deinit(self.io);
        const entries = try transaction.get(self.arena, self.io, &.{UUID.new(id)});
        return if (entries.len > 0) entries[0] else null;
    }

    fn get_local(self: *Fixture, key: []const u8) !?[]const u8 {
        const transaction = try self.storage.begin(self.io, .read);
        defer transaction.deinit(self.io);
        return try transaction.get_local(self.arena, self.io, key);
    }

    fn query(self: *Fixture, q: Storage.Query) ![]const Storage.Entry {
        const transaction = try self.storage.begin(self.io, .read);
        defer transaction.deinit(self.io);
        return try transaction.query(self.arena, self.io, q);
    }

    fn latest_sequence(self: *Fixture) !u64 {
        const entries = try self.query(.{ .order = .descending, .limit = 1 });
        return if (entries.len > 0) entries[0].sequence else 0;
    }

    fn expect_ids(self: *Fixture, q: Storage.Query, expected: []const u128) !void {
        try expect_entry_ids(expected, try self.query(q));
    }

    fn expect_pages(self: *Fixture, q: Storage.Query, expected: []const u128) !void {
        var entries = std.ArrayList(Storage.Entry).empty;
        var page = q;
        page.limit = 2;
        while (true) {
            const results = try self.query(page);
            try testing.expect(results.len <= 2);
            if (results.len == 0) {
                break;
            }
            try entries.appendSlice(self.arena, results);
            const last = results[results.len - 1];
            page.after = .{ .key = last.key, .id = last.block.id };
        }
        try expect_entry_ids(expected, entries.items);
    }
};

fn transaction_block(id: u128, contents: ?[]const u8) Storage.Block {
    return .{
        .id = .new(id),
        .modified_at = .{ .nanoseconds = 1 },
        .kind = "transaction",
        .version = 1,
        .contents = contents,
    };
}

fn expect_entry_ids(expected: []const u128, entries: []const Storage.Entry) !void {
    var ids: [64]u128 = undefined;
    for (ids[0..entries.len], entries) |*id, entry| {
        id.* = entry.block.id.value;
    }
    try testing.expectEqualSlices(u128, expected, ids[0..entries.len]);
}

fn expect_block(expected: Storage.Block, actual: Storage.Block) !void {
    try testing.expectEqual(expected.id, actual.id);
    try testing.expectEqual(expected.modified_at, actual.modified_at);
    try testing.expectEqualStrings(expected.kind, actual.kind);
    try testing.expectEqual(expected.version, actual.version);
    try testing.expectEqual(expected.contents == null, actual.contents == null);
    if (expected.contents) |contents| {
        try testing.expectEqualSlices(u8, contents, actual.contents.?);
    }
}

const cases = struct {
    pub fn blocks_round_trip(f: *Fixture) !void {
        const large = try f.arena.alloc(u8, 2 * 1024 * 1024);
        for (large, 0..) |*byte, i| {
            byte.* = @truncate(i *% 31);
        }
        const blocks = [_]Storage.Block{
            .{ .id = .new(0), .modified_at = .{ .nanoseconds = 0 }, .kind = "", .version = 0, .contents = "" },
            .{ .id = .new(std.math.maxInt(u128)), .modified_at = .{ .nanoseconds = std.math.maxInt(i96) }, .kind = "a:b", .version = std.math.maxInt(u16), .contents = "\x00\xff\x00" },
            .{ .id = .new(3), .modified_at = .{ .nanoseconds = std.math.minInt(i96) }, .kind = "k\x00\xff", .version = 1, .contents = null },
            .{ .id = .new(4), .modified_at = .{ .nanoseconds = -1 }, .kind = "large", .version = 1, .contents = large },
        };
        try f.set(&blocks);
        for (blocks) |block| {
            const entry = (try f.get(block.id.value)).?;
            try expect_block(block, entry.block);
        }
    }

    pub fn set_copies_its_input(f: *Fixture) !void {
        const contents = try f.arena.dupe(u8, "05|a");
        const key = try f.arena.dupe(u8, "key");
        const value = try f.arena.dupe(u8, "value");
        {
            const transaction = try f.storage.begin(f.io, .write);
            defer transaction.deinit(f.io);
            try transaction.set(f.io, &.{transaction_block(1, contents)});
            try transaction.set_local(f.io, key, value);
            @memset(contents, 'x');
            @memset(key, 'x');
            @memset(value, 'x');
            try transaction.commit(f.io);
        }
        try testing.expectEqualStrings("05|a", (try f.get(1)).?.block.contents.?);
        try f.expect_ids(.{ .index = "by_date", .from = "05", .to = "06" }, &.{1});
        try testing.expectEqualStrings("value", (try f.get_local("key")).?);
    }

    pub fn get_skips_missing_blocks_and_keeps_requested_order(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "a"), transaction_block(2, "b"), transaction_block(3, "c") });
        const transaction = try f.storage.begin(f.io, .read);
        defer transaction.deinit(f.io);
        try expect_entry_ids(&.{ 3, 1 }, try transaction.get(f.arena, f.io, &.{ .new(3), .new(9), .new(1) }));
        try expect_entry_ids(&.{}, try transaction.get(f.arena, f.io, &.{}));
        try expect_entry_ids(&.{}, try transaction.get(f.arena, f.io, &.{.new(9)}));
    }

    pub fn empty_storage_has_no_results(f: *Fixture) !void {
        try f.expect_ids(.{}, &.{});
        try f.expect_ids(.{ .index = "by_date" }, &.{});
        try testing.expectEqual(null, try f.get_local("missing"));
    }

    pub fn transaction_sees_its_own_writes(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "01|"), transaction_block(2, "02|") });
        const transaction = try f.storage.begin(f.io, .write);
        defer transaction.deinit(f.io);
        try transaction.set(f.io, &.{ transaction_block(1, "03|"), transaction_block(2, null), transaction_block(3, "00|") });
        try transaction.set_local(f.io, "key", "value");
        try expect_entry_ids(&.{ 3, 1 }, try transaction.query(f.arena, f.io, .{ .index = "by_date" }));
        try expect_entry_ids(&.{ 1, 2, 3 }, try transaction.query(f.arena, f.io, .{}));
        const entries = try transaction.get(f.arena, f.io, &.{.new(1)});
        try testing.expectEqualStrings("03|", entries[0].block.contents.?);
        try testing.expectEqualStrings("value", (try transaction.get_local(f.arena, f.io, "key")).?);
    }

    pub fn rollback_restores_everything(f: *Fixture) !void {
        try expect_undone(f, Storage.Transaction.rollback);
    }

    pub fn deinit_rolls_back(f: *Fixture) !void {
        try expect_undone(f, struct {
            fn leave_open(_: *Storage.Transaction, _: Io) Storage.Error!void {}
        }.leave_open);
    }

    fn expect_undone(f: *Fixture, finish: *const fn (*Storage.Transaction, Io) Storage.Error!void) !void {
        try f.set(&.{ transaction_block(1, "01|"), transaction_block(2, "02|") });
        try f.set_local("kept", "before");
        const sequence = try f.latest_sequence();
        {
            const transaction = try f.storage.begin(f.io, .write);
            defer transaction.deinit(f.io);
            try transaction.set(f.io, &.{ transaction_block(1, "09|"), transaction_block(1, "08|"), transaction_block(2, null), transaction_block(3, "00|") });
            try transaction.set_local(f.io, "kept", "during");
            try transaction.set_local(f.io, "kept", "after");
            try transaction.set_local(f.io, "new", "value");
            try finish(transaction, f.io);
        }
        try f.expect_ids(.{}, &.{ 1, 2 });
        try f.expect_ids(.{ .index = "by_date" }, &.{ 1, 2 });
        try testing.expectEqualStrings("01|", (try f.get(1)).?.block.contents.?);
        try testing.expectEqual(null, try f.get(3));
        try testing.expectEqualStrings("before", (try f.get_local("kept")).?);
        try testing.expectEqual(null, try f.get_local("new"));
        try testing.expectEqual(sequence, try f.latest_sequence());
        try testing.expectEqual(sequence, try f.storage.wait(f.io, 0));
    }

    pub fn finished_transactions_reject_every_call(f: *Fixture) !void {
        for ([_]bool{ true, false }) |should_commit| {
            const transaction = try f.storage.begin(f.io, .write);
            defer transaction.deinit(f.io);
            if (should_commit) {
                try transaction.commit(f.io);
            } else {
                try transaction.rollback(f.io);
            }
            const expected = error.TransactionFinished;
            try testing.expectError(expected, transaction.get(f.arena, f.io, &.{.new(1)}));
            try testing.expectError(expected, transaction.query(f.arena, f.io, .{}));
            try testing.expectError(expected, transaction.set(f.io, &.{transaction_block(1, "a")}));
            try testing.expectError(expected, transaction.get_local(f.arena, f.io, "key"));
            try testing.expectError(expected, transaction.set_local(f.io, "key", "value"));
            try testing.expectError(expected, transaction.commit(f.io));
            try testing.expectError(expected, transaction.rollback(f.io));
        }
    }

    pub fn finishing_lets_the_next_transaction_start(f: *Fixture) !void {
        const modes = [_]Storage.Transaction.Mode{ .write, .read, .write, .write, .read, .read, .write };
        for (modes) |mode| {
            const committed = try f.storage.begin(f.io, mode);
            defer committed.deinit(f.io);
            try committed.commit(f.io);

            const rolled_back = try f.storage.begin(f.io, mode);
            defer rolled_back.deinit(f.io);
            try rolled_back.rollback(f.io);
        }
    }

    pub fn every_set_gets_a_higher_sequence(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "a"), transaction_block(2, "b") });
        const first = (try f.get(1)).?.sequence;
        const second = (try f.get(2)).?.sequence;
        try testing.expect(first > 0);
        try testing.expect(second > first);

        try f.set(&.{transaction_block(2, "b")});
        const third = (try f.get(2)).?.sequence;
        try testing.expect(third > second);

        try f.set(&.{transaction_block(1, null)});
        try testing.expect((try f.get(1)).?.sequence > third);
        try f.expect_ids(.{}, &.{ 2, 1 });
    }

    pub fn set_keeps_the_last_of_repeated_blocks(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "01|"), transaction_block(2, "05|"), transaction_block(1, "09|") });
        try testing.expectEqualStrings("09|", (try f.get(1)).?.block.contents.?);
        try f.expect_ids(.{}, &.{ 2, 1 });
        try f.expect_ids(.{ .index = "by_date" }, &.{ 2, 1 });
    }

    pub fn set_overwrites_even_with_an_older_block(f: *Fixture) !void {
        var block = transaction_block(1, "new");
        block.modified_at = .{ .nanoseconds = 100 };
        try f.set(&.{block});
        const older = Storage.Block{ .id = .new(1), .modified_at = .{ .nanoseconds = 1 }, .kind = "other", .version = 7, .contents = "old" };
        try f.set(&.{older});
        try expect_block(older, (try f.get(1)).?.block);
    }

    pub fn sequence_order_uses_sequence_keys(f: *Fixture) !void {
        for (0..300) |i| {
            try f.set(&.{transaction_block(1 + i % 3, "a")});
        }
        const entries = try f.query(.{});
        try testing.expectEqual(3, entries.len);
        for (entries) |entry| {
            try testing.expectEqualSlices(u8, &Storage.sequence_key(entry.sequence), entry.key);
            const same = (try f.get(entry.block.id.value)).?;
            try testing.expectEqualSlices(u8, entry.key, same.key);
        }
        try f.expect_ids(.{}, &.{ 1, 2, 3 });
        try f.expect_ids(.{ .from = &Storage.sequence_key(entries[1].sequence) }, &.{ 2, 3 });
        try f.expect_ids(.{ .to = &Storage.sequence_key(entries[1].sequence) }, &.{1});
        try f.expect_ids(.{ .from = &Storage.sequence_key(entries[2].sequence + 1) }, &.{});
        try f.expect_pages(.{}, &.{ 1, 2, 3 });
        try f.expect_pages(.{ .order = .descending }, &.{ 3, 2, 1 });
    }

    pub fn index_ranges_orders_and_limits(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "05|"), transaction_block(2, "01|"), transaction_block(3, "09|"), transaction_block(4, "03|") });
        try f.expect_ids(.{ .index = "by_date" }, &.{ 2, 4, 1, 3 });
        try f.expect_ids(.{ .index = "by_date", .order = .descending }, &.{ 3, 1, 4, 2 });
        try f.expect_ids(.{ .index = "by_date", .from = "03", .to = "09" }, &.{ 4, 1 });
        try f.expect_ids(.{ .index = "by_date", .from = "03", .to = "09", .order = .descending }, &.{ 1, 4 });
        try f.expect_ids(.{ .index = "by_date", .from = "09", .to = "03" }, &.{});
        try f.expect_ids(.{ .index = "by_date", .limit = 2 }, &.{ 2, 4 });
        try f.expect_ids(.{ .index = "by_date", .order = .descending, .limit = 1 }, &.{3});
        try f.expect_ids(.{ .index = "by_date", .limit = 0 }, &.{});
        try f.expect_ids(.{ .index = "by_date", .limit = std.math.maxInt(usize) }, &.{ 2, 4, 1, 3 });
        const entries = try f.query(.{ .index = "by_date", .limit = 1 });
        try testing.expectEqualStrings("01", entries[0].key);
        try testing.expectEqual((try f.get(2)).?.sequence, entries[0].sequence);
    }

    pub fn index_ties_page_by_id(f: *Fixture) !void {
        const high = std.math.maxInt(u128);
        try f.set(&.{ transaction_block(high, "05|"), transaction_block(2, "05|"), transaction_block(1, "05|"), transaction_block(4, "01|"), transaction_block(3, "09|") });
        try f.expect_pages(.{ .index = "by_date" }, &.{ 4, 1, 2, high, 3 });
        try f.expect_pages(.{ .index = "by_date", .order = .descending }, &.{ 3, high, 2, 1, 4 });
        try f.expect_pages(.{ .index = "by_date", .from = "05", .to = "06" }, &.{ 1, 2, high });
        try f.expect_ids(.{ .index = "by_date", .after = .{ .key = "04", .id = .new(high) } }, &.{ 1, 2, high, 3 });
    }

    pub fn index_keys_sort_as_bytes(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "\xff"), transaction_block(2, "a"), transaction_block(3, "a\x00"), transaction_block(4, ""), transaction_block(5, "B"), transaction_block(6, "\x00"), transaction_block(7, "a\x00b"), transaction_block(8, "10"), transaction_block(9, "9") });
        try f.expect_pages(.{ .index = "by_contents" }, &.{ 4, 6, 8, 9, 5, 2, 3, 7, 1 });
        try f.expect_ids(.{ .index = "by_contents", .from = "a", .to = "a\x00b" }, &.{ 2, 3 });
        try f.expect_ids(.{ .index = "by_contents", .from = "" }, &.{ 4, 6, 8, 9, 5, 2, 3, 7, 1 });
        try f.expect_ids(.{ .index = "by_contents", .to = "" }, &.{});
    }

    pub fn indexes_follow_block_changes(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "01|"), transaction_block(2, "02|"), transaction_block(3, "no date"), transaction_block(4, "04|") });
        try f.expect_ids(.{ .index = "by_date" }, &.{ 1, 2, 4 });
        try f.expect_ids(.{ .index = "by_contents" }, &.{ 1, 2, 4, 3 });

        try f.set(&.{transaction_block(1, "03|")});
        try f.expect_ids(.{ .index = "by_date" }, &.{ 2, 1, 4 });

        try f.set(&.{transaction_block(2, null)});
        try f.expect_ids(.{ .index = "by_date" }, &.{ 1, 4 });
        try f.expect_ids(.{ .index = "by_contents" }, &.{ 1, 4, 3 });
        try f.expect_ids(.{}, &.{ 3, 4, 1, 2 });
        try testing.expectEqual(null, (try f.get(2)).?.block.contents);

        try f.set(&.{transaction_block(2, "00|")});
        try f.expect_ids(.{ .index = "by_date" }, &.{ 2, 1, 4 });

        var other = transaction_block(4, "04|");
        other.kind = "other";
        try f.set(&.{ other, transaction_block(1, "no date") });
        try f.expect_ids(.{ .index = "by_date" }, &.{2});
        try f.expect_ids(.{ .index = "by_contents" }, &.{ 2, 1, 3 });
    }

    pub fn unknown_index_is_an_error(f: *Fixture) !void {
        try testing.expectError(error.UnknownIndex, f.query(.{ .index = "missing" }));
    }

    pub fn locals_round_trip(f: *Fixture) !void {
        try f.set_local("empty", "");
        try f.set_local("binary\x00key", "\x00\xff");
        try f.set_local("changed", "first");
        try f.set_local("changed", "second");
        try testing.expectEqualStrings("", (try f.get_local("empty")).?);
        try testing.expectEqualStrings("\x00\xff", (try f.get_local("binary\x00key")).?);
        try testing.expectEqual(null, try f.get_local("binary"));
        try testing.expectEqualStrings("second", (try f.get_local("changed")).?);
    }

    pub fn locals_are_not_blocks(f: *Fixture) !void {
        try f.set(&.{transaction_block(1, "a")});
        const sequence = try f.latest_sequence();
        try f.set_local("key", "value");
        try f.set_local("key", "changed");
        try f.expect_ids(.{}, &.{1});
        try testing.expectEqual(sequence, try f.latest_sequence());
        try testing.expectEqual(sequence, try f.storage.wait(f.io, 0));
    }

    pub fn wait_returns_the_latest_sequence(f: *Fixture) !void {
        try f.set(&.{ transaction_block(1, "a"), transaction_block(2, "b") });
        const sequence = try f.latest_sequence();
        try testing.expectEqual(sequence, try f.storage.wait(f.io, 0));
        try testing.expectEqual(sequence, try f.storage.wait(f.io, sequence - 1));
    }

    pub fn wait_wakes_only_on_commit(f: *Fixture) !void {
        try f.set(&.{transaction_block(1, "a")});
        const sequence = try f.latest_sequence();

        var is_awake = std.atomic.Value(bool).init(false);
        var waiter = try f.io.concurrent(wait_and_flag, .{ f, sequence, &is_awake });
        defer _ = waiter.cancel(f.io) catch 0;

        try f.io.sleep(.fromMilliseconds(20), .awake);
        {
            const transaction = try f.storage.begin(f.io, .write);
            defer transaction.deinit(f.io);
            try transaction.set(f.io, &.{transaction_block(2, "b")});
            try f.io.sleep(.fromMilliseconds(20), .awake);
            try testing.expect(!is_awake.load(.seq_cst));
        }
        try f.set_local("key", "value");
        try f.io.sleep(.fromMilliseconds(20), .awake);
        try testing.expect(!is_awake.load(.seq_cst));

        try f.set(&.{transaction_block(3, "c")});
        try testing.expectEqual((try f.get(3)).?.sequence, try waiter.await(f.io));
    }

    pub fn wait_wakes_every_waiter(f: *Fixture) !void {
        var is_awake = std.atomic.Value(bool).init(false);
        var waiters: [3]Io.Future(Storage.Error!u64) = undefined;
        for (&waiters) |*waiter| {
            waiter.* = try f.io.concurrent(wait_and_flag, .{ f, 0, &is_awake });
        }
        try f.io.sleep(.fromMilliseconds(20), .awake);
        try f.set(&.{transaction_block(1, "a")});
        for (&waiters) |*waiter| {
            _ = try waiter.await(f.io);
        }
    }

    pub fn wait_can_be_canceled(f: *Fixture) !void {
        var is_awake = std.atomic.Value(bool).init(false);
        var waiter = try f.io.concurrent(wait_and_flag, .{ f, 0, &is_awake });
        try f.io.sleep(.fromMilliseconds(20), .awake);
        try testing.expectError(error.Canceled, waiter.cancel(f.io));
        try f.set(&.{transaction_block(1, "a")});
    }

    fn wait_and_flag(f: *Fixture, after: u64, is_awake: *std.atomic.Value(bool)) Storage.Error!u64 {
        const sequence = try f.storage.wait(f.io, after);
        is_awake.store(true, .seq_cst);
        return sequence;
    }

    pub fn uncommitted_writes_are_invisible(f: *Fixture) !void {
        try f.set(&.{transaction_block(1, "before")});
        var has_written = Io.Event.unset;
        var writer = try f.io.concurrent(write_and_roll_back, .{ f, &has_written });
        defer writer.cancel(f.io) catch {};

        try has_written.wait(f.io);
        try testing.expectEqualStrings("before", (try f.get(1)).?.block.contents.?);
        try testing.expectEqual(null, try f.get(2));
        try testing.expectEqual(null, try f.get_local("key"));
        try writer.await(f.io);
    }

    fn write_and_roll_back(f: *Fixture, has_written: *Io.Event) anyerror!void {
        const transaction = try f.storage.begin(f.io, .write);
        defer transaction.deinit(f.io);
        try transaction.set(f.io, &.{ transaction_block(1, "during"), transaction_block(2, "during") });
        try transaction.set_local(f.io, "key", "during");
        has_written.set(f.io);
        try f.io.sleep(.fromMilliseconds(50), .awake);
    }

    pub fn reads_are_repeatable(f: *Fixture) !void {
        try f.set(&.{transaction_block(1, "before")});
        try f.set_local("key", "before");

        var writer: ?Io.Future(anyerror!void) = null;
        defer if (writer) |*w| w.cancel(f.io) catch {};
        {
            const transaction = try f.storage.begin(f.io, .read);
            defer transaction.deinit(f.io);
            for (0..3) |_| {
                const entries = try transaction.get(f.arena, f.io, &.{.new(1)});
                try testing.expectEqualStrings("before", entries[0].block.contents.?);
                try testing.expectEqualStrings("before", (try transaction.get_local(f.arena, f.io, "key")).?);
                if (writer == null) {
                    writer = try f.io.concurrent(overwrite, .{f});
                }
                try f.io.sleep(.fromMilliseconds(20), .awake);
            }
        }
        try writer.?.await(f.io);
        try testing.expectEqualStrings("after", (try f.get(1)).?.block.contents.?);
        try testing.expectEqualStrings("after", (try f.get_local("key")).?);
    }

    fn overwrite(f: *Fixture) anyerror!void {
        const transaction = try f.storage.begin(f.io, .write);
        defer transaction.deinit(f.io);
        try transaction.set(f.io, &.{transaction_block(1, "after")});
        try transaction.set_local(f.io, "key", "after");
        try transaction.commit(f.io);
    }

    pub fn concurrent_updates_are_not_lost(f: *Fixture) !void {
        try f.set(&.{transaction_block(1, "0")});
        var writers = Io.Select(union(enum) { finished: anyerror!void }).init(f.io, &.{});
        var results: [4]@TypeOf(writers).Union = undefined;
        writers = .init(f.io, &results);
        defer writers.cancelDiscard();
        for (0..results.len) |_| {
            try writers.concurrent(.finished, increment, .{f});
        }
        for (0..results.len) |_| {
            try (try writers.await()).finished;
        }
        try testing.expectEqualStrings("100", (try f.get(1)).?.block.contents.?);
    }

    fn increment(f: *Fixture) anyerror!void {
        for (0..25) |_| {
            var buffer: [256]u8 = undefined;
            var arena = std.heap.FixedBufferAllocator.init(&buffer);
            const transaction = try f.storage.begin(f.io, .write);
            defer transaction.deinit(f.io);
            const entries = try transaction.get(arena.allocator(), f.io, &.{.new(1)});
            const count = try std.fmt.parseInt(u32, entries[0].block.contents.?, 10);
            const contents = try std.fmt.allocPrint(arena.allocator(), "{d}", .{count + 1});
            try transaction.set(f.io, &.{transaction_block(1, contents)});
            try transaction.commit(f.io);
        }
    }

    pub fn following_sequences_misses_nothing(f: *Fixture) !void {
        var writers = Io.Select(union(enum) { finished: anyerror!void }).init(f.io, &.{});
        var results: [4]@TypeOf(writers).Union = undefined;
        writers = .init(f.io, &results);
        defer writers.cancelDiscard();
        for (0..results.len) |i| {
            try writers.concurrent(.finished, add_blocks, .{ f, i * 25 });
        }

        var is_seen: [100]bool = @splat(false);
        var seen: usize = 0;
        var sequence: u64 = 0;
        while (seen < is_seen.len) {
            _ = try f.storage.wait(f.io, sequence);
            const entries = try f.query(.{ .from = &Storage.sequence_key(sequence + 1) });
            try testing.expect(entries.len > 0);
            for (entries) |entry| {
                try testing.expect(entry.sequence > sequence);
                sequence = entry.sequence;
                const id: usize = @intCast(entry.block.id.value);
                try testing.expect(!is_seen[id]);
                is_seen[id] = true;
                seen += 1;
            }
        }
        for (0..results.len) |_| {
            try (try writers.await()).finished;
        }
    }

    fn add_blocks(f: *Fixture, first: usize) anyerror!void {
        for (first..first + 25) |id| {
            try f.set(&.{transaction_block(id, "a")});
        }
    }
};

const persistent_cases = struct {
    pub fn reopening_keeps_everything(f: *Fixture) !void {
        const block = Storage.Block{ .id = .new(5), .modified_at = .{ .nanoseconds = -7 }, .kind = "other", .version = 3, .contents = "\x00\xff" };
        try f.set(&.{ transaction_block(1, "02|"), transaction_block(2, "01|"), transaction_block(3, null), block });
        try f.set_local("key", "value");
        const before = try f.query(.{});

        try f.reopen(&.{ BY_DATE, BY_CONTENTS });
        const after = try f.query(.{});
        try testing.expectEqual(before.len, after.len);
        for (before, after) |expected, actual| {
            try expect_block(expected.block, actual.block);
            try testing.expectEqual(expected.sequence, actual.sequence);
        }
        try f.expect_ids(.{ .index = "by_date" }, &.{ 2, 1 });
        try testing.expectEqualStrings("value", (try f.get_local("key")).?);

        const sequence = before[before.len - 1].sequence;
        try testing.expectEqual(sequence, try f.storage.wait(f.io, 0));
        try f.set(&.{transaction_block(6, "a")});
        try testing.expect((try f.get(6)).?.sequence > sequence);
    }

    pub fn uncommitted_writes_do_not_survive_reopening(f: *Fixture) !void {
        try f.set(&.{transaction_block(1, "a")});
        {
            const transaction = try f.storage.begin(f.io, .write);
            defer transaction.deinit(f.io);
            try transaction.set(f.io, &.{transaction_block(2, "b")});
        }
        try f.reopen(&.{ BY_DATE, BY_CONTENTS });
        try f.expect_ids(.{}, &.{1});
    }

    pub fn changed_indexes_are_rebuilt(f: *Fixture) !void {
        var other = transaction_block(4, "00|");
        other.kind = "other";
        try f.set(&.{ transaction_block(1, "01|z"), transaction_block(2, "02|a"), transaction_block(3, null), other });
        const sequence = try f.latest_sequence();

        try f.reopen(&.{BY_DATE});
        try f.expect_ids(.{ .index = "by_date" }, &.{ 1, 2 });
        try testing.expectError(error.UnknownIndex, f.query(.{ .index = "by_contents" }));
        try f.set(&.{transaction_block(5, "00|")});

        try f.reopen(&.{ BY_CONTENTS, BY_DATE });
        try f.expect_ids(.{ .index = "by_contents" }, &.{ 5, 1, 2 });
        try f.expect_ids(.{ .index = "by_date" }, &.{ 5, 1, 2 });

        const by_last_byte = Storage.Index{ .name = "by_date", .version = 2, .kind = "transaction", .key = last_byte_key };
        try f.reopen(&.{by_last_byte});
        try f.expect_ids(.{ .index = "by_date" }, &.{ 2, 1, 5 });

        var by_other_kind = BY_DATE;
        by_other_kind.version = by_last_byte.version;
        by_other_kind.kind = "other";
        try f.reopen(&.{by_other_kind});
        try f.expect_ids(.{ .index = "by_date" }, &.{4});
        try testing.expectEqual(sequence + 1, try f.latest_sequence());
    }

    fn last_byte_key(allocator: std.mem.Allocator, block: *const Storage.Block) Storage.Error!?[]const u8 {
        _ = allocator;
        const contents = block.contents.?;
        return contents[contents.len - 1 ..];
    }
};
