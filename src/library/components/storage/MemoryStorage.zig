const MemoryStorage = @This();

const std = @import("std");
const Io = std.Io;

const Storage = @import("../../interfaces/Storage.zig");
const UUID = @import("../../UUID.zig");

const Record = struct {
    arena: std.heap.ArenaAllocator,
    block: Storage.Block,
    index_keys: []const ?[]const u8,
    sequence: u64,
    sequence_key: [8]u8,

    fn deinit(self: Record) void {
        self.arena.deinit();
    }
};

allocator: std.mem.Allocator,
interface: Storage,
changed: Io.Condition,
indexes: []const Storage.Index,
locals: std.StringHashMapUnmanaged([]const u8),
mutex: Io.Mutex,
records: std.AutoHashMapUnmanaged(UUID, Record),
sequence: u64,

pub fn init(allocator: std.mem.Allocator, indexes: []const Storage.Index) !MemoryStorage {
    return .{
        .allocator = allocator,
        .interface = .{
            .vtable = &.{
                .begin = &begin,
                .wait = &wait,
            },
        },
        .changed = .init,
        .indexes = try allocator.dupe(Storage.Index, indexes),
        .locals = .empty,
        .mutex = .init,
        .records = .empty,
        .sequence = 0,
    };
}

pub fn deinit(self: *MemoryStorage) void {
    var records = self.records.valueIterator();
    while (records.next()) |record| {
        record.deinit();
    }
    self.records.deinit(self.allocator);

    var locals = self.locals.iterator();
    while (locals.next()) |local| {
        self.allocator.free(local.key_ptr.*);
        self.allocator.free(local.value_ptr.*);
    }
    self.locals.deinit(self.allocator);

    self.allocator.free(self.indexes);
}

fn begin(s: *Storage, io: Io, mode: Storage.Transaction.Mode) Storage.Error!*Storage.Transaction {
    const self: *MemoryStorage = @fieldParentPtr("interface", s);

    const transaction = try self.allocator.create(Transaction);
    errdefer self.allocator.destroy(transaction);

    try self.mutex.lock(io);
    transaction.* = .{
        .interface = .{
            .vtable = &.{
                .get = &Transaction.get,
                .query = &Transaction.query,
                .set = &Transaction.set,
                .get_local = &Transaction.get_local,
                .set_local = &Transaction.set_local,
                .commit = &Transaction.commit,
                .rollback = &Transaction.rollback,
                .deinit = &Transaction.deinit,
            },
        },
        .mode = mode,
        .parent = self,
        .replaced_locals = .empty,
        .replaced_records = .empty,
        .starting_sequence = self.sequence,
    };
    return &transaction.interface;
}

fn wait(s: *Storage, io: Io, after: u64) Storage.Error!u64 {
    const self: *MemoryStorage = @fieldParentPtr("interface", s);

    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    while (self.sequence <= after) {
        try self.changed.wait(io, &self.mutex);
    }
    return self.sequence;
}

fn create_record(self: *const MemoryStorage, block: Storage.Block, sequence: u64) Storage.Error!Record {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    errdefer arena.deinit();
    const allocator = arena.allocator();

    const owned_block = try dupe_block(allocator, block);
    const index_keys = try allocator.alloc(?[]const u8, self.indexes.len);
    for (index_keys, self.indexes) |*index_key, index| {
        index_key.* = try self.create_index_key(allocator, index, &owned_block);
    }

    return .{
        .arena = arena,
        .block = owned_block,
        .index_keys = index_keys,
        .sequence = sequence,
        .sequence_key = Storage.sequence_key(sequence),
    };
}

fn create_index_key(
    self: *const MemoryStorage,
    allocator: std.mem.Allocator,
    index: Storage.Index,
    block: *const Storage.Block,
) Storage.Error!?[]const u8 {
    if (block.contents == null or !std.mem.eql(u8, block.kind, index.kind)) {
        return null;
    }

    var scratch = std.heap.ArenaAllocator.init(self.allocator);
    defer scratch.deinit();
    const key = try index.key(scratch.allocator(), block) orelse return null;
    return try allocator.dupe(u8, key);
}

fn dupe_block(allocator: std.mem.Allocator, block: Storage.Block) Storage.Error!Storage.Block {
    return .{
        .id = block.id,
        .modified_at = block.modified_at,
        .kind = try allocator.dupe(u8, block.kind),
        .version = block.version,
        .contents = if (block.contents) |contents| try allocator.dupe(u8, contents) else null,
    };
}

const Transaction = struct {
    interface: Storage.Transaction,
    mode: Storage.Transaction.Mode,
    parent: *MemoryStorage,
    replaced_locals: std.ArrayList(ReplacedLocal),
    replaced_records: std.ArrayList(ReplacedRecord),
    starting_sequence: u64,

    const ReplacedLocal = struct {
        key: []const u8,
        previous: ?[]const u8,
    };

    const ReplacedRecord = struct {
        id: UUID,
        previous: ?Record,
    };

    const Match = struct {
        key: []const u8,
        record: *const Record,

        fn less_than(order: Storage.Query.Order, a: Match, b: Match) bool {
            return precedes(order, a.cursor(), b.cursor());
        }

        fn cursor(self: Match) Storage.Cursor {
            return .{ .key = self.key, .id = self.record.block.id };
        }
    };

    fn get(
        t: *Storage.Transaction,
        arena: std.mem.Allocator,
        io: Io,
        ids: []const UUID,
    ) Storage.Error![]const Storage.Entry {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);

        var entries = std.ArrayList(Storage.Entry).empty;
        for (ids) |id| {
            const record = self.parent.records.getPtr(id) orelse continue;
            try entries.append(arena, try create_entry(arena, .{
                .key = &record.sequence_key,
                .record = record,
            }));
        }
        return try entries.toOwnedSlice(arena);
    }

    fn query(
        t: *Storage.Transaction,
        arena: std.mem.Allocator,
        io: Io,
        q: Storage.Query,
    ) Storage.Error![]const Storage.Entry {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);

        const index: ?usize = if (q.index) |name| try self.find_index(name) else null;

        var matches = std.ArrayList(Match).empty;
        defer matches.deinit(self.parent.allocator);

        var records = self.parent.records.valueIterator();
        while (records.next()) |record| {
            const key = if (index) |i| record.index_keys[i] orelse continue else &record.sequence_key;
            const match = Match{ .key = key, .record = record };
            if (q.from) |from| {
                if (std.mem.order(u8, key, from) == .lt) continue;
            }
            if (q.to) |to| {
                if (std.mem.order(u8, key, to) != .lt) continue;
            }
            if (q.after) |after| {
                if (!precedes(q.order, after, match.cursor())) continue;
            }
            try matches.append(self.parent.allocator, match);
        }
        std.mem.sortUnstable(Match, matches.items, q.order, Match.less_than);

        const count = @min(matches.items.len, q.limit orelse matches.items.len);
        const entries = try arena.alloc(Storage.Entry, count);
        for (entries, matches.items[0..count]) |*entry, match| {
            entry.* = try create_entry(arena, match);
        }
        return entries;
    }

    fn set(t: *Storage.Transaction, io: Io, blocks: []const Storage.Block) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        std.debug.assert(self.mode == .write);

        const parent = self.parent;
        try self.replaced_records.ensureUnusedCapacity(parent.allocator, blocks.len);
        for (blocks) |block| {
            const record = try parent.create_record(block, parent.sequence + 1);
            errdefer record.deinit();

            const result = try parent.records.getOrPut(parent.allocator, block.id);
            self.replaced_records.appendAssumeCapacity(.{
                .id = block.id,
                .previous = if (result.found_existing) result.value_ptr.* else null,
            });
            result.value_ptr.* = record;
            parent.sequence = record.sequence;
        }
    }

    fn get_local(
        t: *Storage.Transaction,
        arena: std.mem.Allocator,
        io: Io,
        key: []const u8,
    ) Storage.Error!?[]const u8 {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        const value = self.parent.locals.get(key) orelse return null;
        return try arena.dupe(u8, value);
    }

    fn set_local(t: *Storage.Transaction, io: Io, key: []const u8, value: []const u8) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        std.debug.assert(self.mode == .write);

        const allocator = self.parent.allocator;
        const locals = &self.parent.locals;
        try self.replaced_locals.ensureUnusedCapacity(allocator, 1);
        try locals.ensureUnusedCapacity(allocator, 1);

        const owned_value = try allocator.dupe(u8, value);
        errdefer allocator.free(owned_value);

        if (locals.getEntry(key)) |local| {
            self.replaced_locals.appendAssumeCapacity(.{
                .key = local.key_ptr.*,
                .previous = local.value_ptr.*,
            });
            local.value_ptr.* = owned_value;
        } else {
            const owned_key = try allocator.dupe(u8, key);
            self.replaced_locals.appendAssumeCapacity(.{ .key = owned_key, .previous = null });
            locals.putAssumeCapacityNoClobber(owned_key, owned_value);
        }
    }

    fn commit(t: *Storage.Transaction, io: Io) Storage.Error!void {
        const self: *Transaction = @fieldParentPtr("interface", t);

        for (self.replaced_records.items) |replaced| {
            if (replaced.previous) |previous| previous.deinit();
        }
        for (self.replaced_locals.items) |replaced| {
            if (replaced.previous) |previous| self.parent.allocator.free(previous);
        }
        if (self.parent.sequence != self.starting_sequence) {
            self.parent.changed.broadcast(io);
        }
        self.parent.mutex.unlock(io);
    }

    fn rollback(t: *Storage.Transaction, io: Io) void {
        const self: *Transaction = @fieldParentPtr("interface", t);

        const records = &self.parent.records;
        while (self.replaced_records.pop()) |replaced| {
            const current = records.getPtr(replaced.id).?;
            current.deinit();
            if (replaced.previous) |previous| {
                current.* = previous;
            } else {
                _ = records.remove(replaced.id);
            }
        }

        const allocator = self.parent.allocator;
        const locals = &self.parent.locals;
        while (self.replaced_locals.pop()) |replaced| {
            const current = locals.getPtr(replaced.key).?;
            allocator.free(current.*);
            if (replaced.previous) |previous| {
                current.* = previous;
            } else {
                _ = locals.remove(replaced.key);
                allocator.free(replaced.key);
            }
        }

        self.parent.sequence = self.starting_sequence;
        self.parent.mutex.unlock(io);
    }

    fn deinit(t: *Storage.Transaction) void {
        const self: *Transaction = @fieldParentPtr("interface", t);

        const allocator = self.parent.allocator;
        self.replaced_records.deinit(allocator);
        self.replaced_locals.deinit(allocator);
        allocator.destroy(self);
    }

    fn find_index(self: *const Transaction, name: []const u8) Storage.Error!usize {
        for (self.parent.indexes, 0..) |index, i| {
            if (std.mem.eql(u8, index.name, name)) return i;
        }
        return error.UnknownIndex;
    }

    fn create_entry(allocator: std.mem.Allocator, match: Match) Storage.Error!Storage.Entry {
        return .{
            .block = try dupe_block(allocator, match.record.block),
            .sequence = match.record.sequence,
            .key = try allocator.dupe(u8, match.key),
        };
    }

    fn precedes(order: Storage.Query.Order, a: Storage.Cursor, b: Storage.Cursor) bool {
        const ascending = std.mem.order(u8, a.key, b.key).differ() orelse std.math.order(a.id.value, b.id.value);
        return switch (order) {
            .ascending => ascending == .lt,
            .descending => ascending == .gt,
        };
    }
};

test "storage test suite" {
    const test_suite = @import("test_suite.zig");

    const MemoryHarness = struct {
        interface: test_suite.Harness = .{
            .vtable = &.{ .open = open, .close = close, .reset = reset },
            .is_persistent = false,
        },
        storage: MemoryStorage = undefined,

        fn open(
            h: *test_suite.Harness,
            allocator: std.mem.Allocator,
            _: Io,
            indexes: []const Storage.Index,
        ) anyerror!*Storage {
            const self: *@This() = @fieldParentPtr("interface", h);
            self.storage = try .init(allocator, indexes);
            return &self.storage.interface;
        }

        fn close(h: *test_suite.Harness, _: Io) void {
            const self: *@This() = @fieldParentPtr("interface", h);
            self.storage.deinit();
        }

        fn reset(_: *test_suite.Harness, _: Io) anyerror!void {}
    };

    var harness = MemoryHarness{};
    try test_suite.run(std.testing.allocator, std.testing.io, &harness.interface);
}
