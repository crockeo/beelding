const MemoryStorage = @This();

const std = @import("std");
const Clock = std.Io.Clock;
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const Storage = @import("../Storage.zig");
const UUID = @import("../UUID.zig");

// TODO: clarify the intended semantics here.
// MemoryStorage will be reference implementation.
// Should we freeze a snapshot of items when we make a txn?

// TODO: use mutexes to lock transaction + memory storage
// so that concurrent access cannot cause problems

allocator: std.mem.Allocator,
interface: Storage,
peer_sync_timestamps: std.AutoHashMap(Ed25519.PublicKey, Timestamp),
store: std.AutoHashMap(UUID, Storage.Block),

pub fn init(allocator: std.mem.Allocator) MemoryStorage {
    return .{
        .allocator = allocator,
        .interface = .{
            .vtable = &.{
                .begin = &begin,
                .get_peer_sync_timestamp = &get_peer_sync_timestamp,
                .set_peer_sync_timestamp = &set_peer_sync_timestamp,
            },
        },
        .peer_sync_timestamps = .init(allocator),
        .store = .init(allocator),
    };
}

pub fn deinit(self: *MemoryStorage) void {
    self.peer_sync_timestamps.deinit();
    var iter = self.store.valueIterator();
    while (iter.next()) |block| {
        block.deinit(self.allocator);
    }
    self.store.deinit();
}

fn begin(s: *Storage, io: Io) Storage.Error!*Storage.Transaction {
    _ = io;
    const self: *MemoryStorage = @fieldParentPtr("interface", s);
    const txn = try self.allocator.create(Transaction);
    errdefer self.allocator.destroy(txn);
    txn.* = .{
        .allocator = self.allocator,
        .interface = .{
            .vtable = &.{
                .commit = &Transaction.commit,
                .rollback = &Transaction.rollback,
                .get_many = &Transaction.get_many,
                .set_many = &Transaction.set_many,
                .list_since = &Transaction.list_since,
            },
        },
        .parent = self,
        .store = .init(self.allocator),
    };

    return &txn.interface;
}

fn get_peer_sync_timestamp(
    s: *Storage,
    io: Io,
    peer_public_key: Ed25519.PublicKey,
) Storage.Error!?Timestamp {
    _ = io;
    const self: *const MemoryStorage = @fieldParentPtr("interface", s);
    return self.peer_sync_timestamps.get(peer_public_key);
}

fn set_peer_sync_timestamp(
    s: *Storage,
    io: Io,
    peer_public_key: Ed25519.PublicKey,
    timestamp: Timestamp,
) Storage.Error!void {
    _ = io;
    const self: *MemoryStorage = @fieldParentPtr("interface", s);
    try self.peer_sync_timestamps.put(peer_public_key, timestamp);
}

pub const Transaction = struct {
    allocator: std.mem.Allocator,
    interface: Storage.Transaction,
    parent: *MemoryStorage,
    store: std.AutoHashMap(UUID, Storage.Block),

    fn deinit(self: *Transaction) void {
        {
            var blocks = self.store.valueIterator();
            while (blocks.next()) |block| {
                block.deinit(self.allocator);
            }
        }
        self.store.deinit();
        self.allocator.destroy(self);
    }

    fn commit(t: *Storage.Transaction, io: Io) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        defer self.deinit();

        var required_capacity: usize = 0;
        {
            var iter = self.store.keyIterator();
            while (iter.next()) |key| {
                if (!self.parent.store.contains(key.*)) {
                    required_capacity += 1;
                }
            }
        }
        try self.parent.store.ensureUnusedCapacity(@intCast(required_capacity));

        var pending_blocks = std.ArrayList(Storage.Block).empty;
        defer {
            pending_blocks.deinit(self.allocator);
        }
        {
            errdefer {
                for (pending_blocks.items) |block| {
                    block.deinit(self.parent.allocator);
                }
            }
            try pending_blocks.ensureTotalCapacity(self.allocator, self.store.count());
            var iter = self.store.valueIterator();
            while (iter.next()) |block| {
                pending_blocks.appendAssumeCapacity(try block.dupe(self.parent.allocator));
            }
        }

        for (pending_blocks.items) |block| {
            const gop = self.parent.store.getOrPutAssumeCapacity(block.id);
            if (gop.found_existing) {
                gop.value_ptr.deinit(self.parent.allocator);
            }
            gop.value_ptr.* = block;
        }
    }

    fn rollback(t: *Storage.Transaction, io: Io) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        defer self.deinit();
    }

    fn get_many(t: *Storage.Transaction, allocator: std.mem.Allocator, io: Io, ids: []const UUID) Storage.Error![]const Storage.Block {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);

        var blocks = std.ArrayList(Storage.Block).empty;
        errdefer {
            for (blocks.items) |block| {
                block.deinit(allocator);
            }
            blocks.deinit(allocator);
        }

        for (ids) |id| {
            const block = blk: {
                if (self.store.get(id)) |block| {
                    break :blk block;
                }
                if (self.parent.store.get(id)) |block| {
                    break :blk block;
                }
                // TODO: handle missing blocks somehow?
                continue;
            };
            const block_dupe = try block.dupe(allocator);
            errdefer block_dupe.deinit(allocator);
            try blocks.append(allocator, block_dupe);
        }

        return try blocks.toOwnedSlice(allocator);
    }

    fn set_many(t: *Storage.Transaction, io: Io, blocks: []const Storage.Block) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);

        var required_capacity: usize = 0;
        for (blocks) |block| {
            if (!self.store.contains(block.id)) {
                required_capacity += 1;
            }
        }
        try self.store.ensureUnusedCapacity(@intCast(required_capacity));

        var pending_blocks = std.ArrayList(Storage.Block).empty;
        defer {
            pending_blocks.deinit(self.allocator);
        }
        errdefer {
            for (pending_blocks.items) |block| {
                block.deinit(self.allocator);
            }
        }
        try pending_blocks.ensureTotalCapacity(self.allocator, blocks.len);
        for (blocks) |block| {
            pending_blocks.appendAssumeCapacity(try block.dupe(self.allocator));
        }
        for (pending_blocks.items) |block| {
            const gop = self.store.getOrPutAssumeCapacity(block.id);
            if (gop.found_existing) {
                gop.value_ptr.deinit(self.allocator);
            }
            gop.value_ptr.* = block;
        }
    }

    fn list_since(t: *Storage.Transaction, allocator: std.mem.Allocator, io: Io, node_modified_since: Timestamp) Storage.Error![]const Storage.Block {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);

        var array = std.ArrayList(Storage.Block).empty;
        errdefer {
            for (array.items) |block| {
                block.deinit(allocator);
            }
            array.deinit(allocator);
        }

        var iter = self.store.valueIterator();
        while (iter.next()) |block| {
            try append_since(allocator, &array, block, node_modified_since);
        }

        var parent_iter = self.parent.store.valueIterator();
        while (parent_iter.next()) |block| {
            if (self.store.contains(block.id)) {
                continue;
            }
            try append_since(allocator, &array, block, node_modified_since);
        }

        return try array.toOwnedSlice(allocator);
    }

    fn append_since(
        allocator: std.mem.Allocator,
        array: *std.ArrayList(Storage.Block),
        block: *const Storage.Block,
        node_modified_since: Timestamp,
    ) Storage.Error!void {
        if (block.node_modified_at.nanoseconds < node_modified_since.nanoseconds) {
            return;
        }
        const block_copy = try block.dupe(allocator);
        errdefer block_copy.deinit(allocator);
        try array.append(allocator, block_copy);
    }
};

test "memory storage test suite" {
    const test_suite = @import("./tests/root.zig");

    const MemoryFactory = struct {
        const factory = test_suite.StorageFactory{
            .init = @This().init,
            .deinit = @This().deinit,
        };

        fn init() test_suite.Error!*Storage {
            const memory_storage = try std.testing.allocator.create(MemoryStorage);
            memory_storage.* = .init(std.testing.allocator);
            return &memory_storage.interface;
        }

        fn deinit(impl: *Storage) void {
            const memory: *MemoryStorage = @fieldParentPtr("interface", impl);
            memory.deinit();
            memory.allocator.destroy(memory);
        }
    };

    try test_suite.run_full_suite(
        std.testing.allocator,
        std.testing.io,
        MemoryFactory.factory,
    );
}
