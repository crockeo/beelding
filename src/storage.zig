const std = @import("std");
const Io = std.Io;

const UUID = @import("UUID.zig");

pub const Error = error{
    // TODO: populate error set
    OutOfMemory,
};

pub const Storage = struct {
    vtable: *const VTable,

    pub const VTable = struct {
        /// Begins a transaction.
        begin: *const fn (s: *Storage, io: Io) Error!*Transaction,
    };

    pub fn begin(self: *Storage, io: Io) Error!*Transaction {
        return self.vtable.begin(self, io);
    }
};

pub const Block = struct {
    id: UUID,
    contents: []const u8,

    pub fn deinit(self: *const Block, allocator: std.mem.Allocator) void {
        allocator.free(self.contents);
    }

    pub fn dupe(self: *const Block, allocator: std.mem.Allocator) error{OutOfMemory}!Block {
        return .{
            .id = self.id,
            .contents = try allocator.dupe(u8, self.contents),
        };
    }
};

pub const Transaction = struct {
    vtable: *const Transaction.VTable,

    pub const VTable = struct {
        /// Commits the transaction to the datastore.
        commit: *const fn (t: *Transaction, io: Io) Error!void,

        /// Rolls back the transaction.
        rollback: *const fn (t: *Transaction, io: Io) Error!void,

        /// Gets a single `Block`.
        /// The caller is responsible for freeing the returned `Block`.
        /// This should be implemented with semantics like `SELECT FOR UPDATE.`
        get: *const fn (t: *Transaction, allocator: std.mem.Allocator, io: Io, id: UUID) Error!?Block = Transaction.default_get,

        /// Sets a single `Block`.
        set: *const fn (t: *Transaction, io: Io, block: Block) Error!void = Transaction.default_set,

        /// Gets many `Block`s.
        /// The caller is responsible for freeing both
        /// the returned slice and each `Block` within the slice.
        /// This should be implemented with semantics like `SELECT FOR UPDATE.`
        get_many: *const fn (t: *Transaction, allocator: std.mem.Allocator, io: Io, ids: []const UUID) Error![]const Block,

        /// Sets multiple `Block`s.
        set_many: *const fn (t: *Transaction, io: Io, blocks: []const Block) Error!void,
    };

    pub fn commit(self: *Transaction, io: Io) Error!void {
        return self.vtable.commit(self, io);
    }

    pub fn rollback(self: *Transaction, io: Io) Error!void {
        return self.vtable.rollback(self, io);
    }

    pub fn get(self: *Transaction, allocator: std.mem.Allocator, io: Io, id: UUID) Error!?Block {
        return self.vtable.get(self, allocator, io, id);
    }

    pub fn set(self: *Transaction, io: Io, block: Block) Error!void {
        return self.vtable.set(self, io, block);
    }

    pub fn get_many(self: *Transaction, allocator: std.mem.Allocator, io: Io, ids: []const UUID) Error![]const Block {
        return self.vtable.get_many(self, allocator, io, ids);
    }

    pub fn set_many(self: *Transaction, io: Io, blocks: []const Block) Error!void {
        return self.vtable.set_many(self, io, blocks);
    }

    fn default_get(t: *Transaction, allocator: std.mem.Allocator, io: Io, id: UUID) Error!?Block {
        const entries = try t.vtable.get_many(t, allocator, io, &.{id});
        defer allocator.free(entries);
        if (entries.len == 0) {
            return null;
        }
        return entries[0];
    }

    fn default_set(t: *Transaction, io: Io, block: Block) Error!void {
        try t.vtable.set_many(t, io, &.{block});
    }
};
