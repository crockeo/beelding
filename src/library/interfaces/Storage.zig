const Storage = @This();

const std = @import("std");
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const UUID = @import("../UUID.zig");

vtable: *const VTable,

pub const Error = Io.Cancelable ||
    std.mem.Allocator.Error || error{
    StorageFailed,
    TransactionFinished,
    UnknownIndex,
};

pub const VTable = struct {
    begin: *const fn (s: *Storage, io: Io, mode: Transaction.Mode) Error!*Transaction,
    wait: *const fn (s: *Storage, io: Io, after: u64) Error!u64,
};

pub fn begin(self: *Storage, io: Io, mode: Transaction.Mode) Error!*Transaction {
    return self.vtable.begin(self, io, mode);
}

pub fn wait(self: *Storage, io: Io, after: u64) Error!u64 {
    return self.vtable.wait(self, io, after);
}

pub const Transaction = struct {
    vtable: *const Transaction.VTable,
    finished: bool = false,

    pub const Mode = enum { read, write };

    pub const VTable = struct {
        get: *const fn (t: *Transaction, arena: std.mem.Allocator, io: Io, ids: []const UUID) Error![]const Entry,
        query: *const fn (t: *Transaction, arena: std.mem.Allocator, io: Io, q: Query) Error![]const Entry,
        set: *const fn (t: *Transaction, io: Io, blocks: []const Block) Error!void,
        get_local: *const fn (t: *Transaction, arena: std.mem.Allocator, io: Io, key: []const u8) Error!?[]const u8,
        set_local: *const fn (t: *Transaction, io: Io, key: []const u8, value: []const u8) Error!void,
        commit: *const fn (t: *Transaction, io: Io) Error!void,
        rollback: *const fn (t: *Transaction, io: Io) void,
        deinit: *const fn (t: *Transaction) void,
    };

    pub fn get(self: *Transaction, arena: std.mem.Allocator, io: Io, ids: []const UUID) Error![]const Entry {
        try self.check_active();
        return self.vtable.get(self, arena, io, ids);
    }

    pub fn query(self: *Transaction, arena: std.mem.Allocator, io: Io, q: Query) Error![]const Entry {
        try self.check_active();
        return self.vtable.query(self, arena, io, q);
    }

    pub fn set(self: *Transaction, io: Io, blocks: []const Block) Error!void {
        try self.check_active();
        return self.vtable.set(self, io, blocks);
    }

    pub fn get_local(self: *Transaction, arena: std.mem.Allocator, io: Io, key: []const u8) Error!?[]const u8 {
        try self.check_active();
        return self.vtable.get_local(self, arena, io, key);
    }

    pub fn set_local(self: *Transaction, io: Io, key: []const u8, value: []const u8) Error!void {
        try self.check_active();
        return self.vtable.set_local(self, io, key, value);
    }

    pub fn commit(self: *Transaction, io: Io) Error!void {
        try self.check_active();
        try self.vtable.commit(self, io);
        self.finished = true;
    }

    pub fn rollback(self: *Transaction, io: Io) Error!void {
        try self.check_active();
        self.vtable.rollback(self, io);
        self.finished = true;
    }

    pub fn deinit(self: *Transaction, io: Io) void {
        if (!self.finished) {
            self.vtable.rollback(self, io);
        }
        self.vtable.deinit(self);
    }

    fn check_active(self: *const Transaction) Error!void {
        if (self.finished) {
            return error.TransactionFinished;
        }
    }
};

pub const Block = struct {
    id: UUID,
    modified_at: Timestamp,
    kind: []const u8,
    version: u16,
    contents: ?[]const u8,

    pub fn supersedes(self: *const Block, other: *const Block) bool {
        if (self.modified_at.nanoseconds != other.modified_at.nanoseconds) {
            return self.modified_at.nanoseconds > other.modified_at.nanoseconds;
        }
        const contents = self.contents orelse return other.contents != null;
        const other_contents = other.contents orelse return false;
        if (self.version != other.version) {
            return self.version > other.version;
        }
        return switch (std.mem.order(u8, self.kind, other.kind)) {
            .lt => false,
            .eq => std.mem.order(u8, contents, other_contents) == .gt,
            .gt => true,
        };
    }
};

pub const Entry = struct {
    block: Block,
    sequence: u64,
    key: []const u8,
};

pub fn sequence_key(sequence: u64) [8]u8 {
    var key: [8]u8 = undefined;
    std.mem.writeInt(u64, &key, sequence, .big);
    return key;
}

pub const Index = struct {
    name: []const u8,
    version: u16,
    kind: []const u8,
    key: *const fn (allocator: std.mem.Allocator, block: *const Block) Error!?[]const u8,
};

pub const Query = struct {
    index: ?[]const u8 = null,
    from: ?[]const u8 = null,
    to: ?[]const u8 = null,
    after: ?Cursor = null,
    order: Order = .ascending,
    limit: ?usize = null,

    pub const Order = enum { ascending, descending };
};

pub const Cursor = struct {
    key: []const u8,
    id: UUID,
};
