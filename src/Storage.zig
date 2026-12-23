const Storage = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const UUID = @import("UUID.zig");

vtable: *const VTable,

pub const Error = error{
    // TODO: populate error set
    OutOfMemory,
};

pub const VTable = struct {
    // TODO: I really don't like this ad-hoc "get / set sync timestamp" thing.
    // It should work just fine but it doesn't feel like the right abstraction.

    /// Begins a transaction.
    begin: *const fn (s: *Storage, io: Io) Error!*Transaction,

    /// Returns the latest modification time for a peer.
    get_peer_sync_timestamp: *const fn (
        s: *Storage,
        io: Io,
        peer_public_key: Ed25519.PublicKey,
    ) Error!?Timestamp,

    /// Sets the latest modification time for a peer.
    set_peer_sync_timestamp: *const fn (
        s: *Storage,
        io: Io,
        peer_public_key: Ed25519.PublicKey,
        timestamp: Timestamp,
    ) Error!void,
};

pub fn begin(self: *Storage, io: Io) Error!*Transaction {
    return self.vtable.begin(self, io);
}

pub fn get_peer_sync_timestamp(
    self: *Storage,
    io: Io,
    peer_public_key: Ed25519.PublicKey,
) Error!?Timestamp {
    return try self.vtable.get_peer_sync_timestamp(self, io, peer_public_key);
}

pub fn set_peer_sync_timestamp(
    self: *Storage,
    io: Io,
    peer_public_key: Ed25519.PublicKey,
    timestamp: Timestamp,
) Error!void {
    return try self.vtable.set_peer_sync_timestamp(self, io, peer_public_key, timestamp);
}

pub const Block = struct {
    /// The globally unique identifer of the block.
    id: UUID,

    /// The time that this Block was last modified.
    modified_at: Timestamp,

    /// The time that this node's copy of the Block was last changed.
    /// Note that this will often be newer than `modified_at`,
    /// because this is set to the *current time* any time the `Block` is modified.
    node_modified_at: Timestamp,

    /// The kind of Block that this represents.
    /// Hierarchically namespaced with colon separators.
    kind: []const u8,

    /// The version of the schema associated with the `kind`.
    version: u16,

    /// An opaque blob of contents that belong to the application using beelding.
    contents: []const u8,

    pub fn deinit(self: *const Block, allocator: std.mem.Allocator) void {
        allocator.free(self.contents);
        allocator.free(self.kind);
    }

    pub fn dupe(self: *const Block, allocator: std.mem.Allocator) error{OutOfMemory}!Block {
        const kind = try allocator.dupe(u8, self.kind);
        errdefer allocator.free(kind);

        const contents = try allocator.dupe(u8, self.contents);
        errdefer allocator.free(contents);

        return .{
            .contents = contents,
            .id = self.id,
            .kind = kind,
            .modified_at = self.modified_at,
            .node_modified_at = self.node_modified_at,
            .version = self.version,
        };
    }

    pub fn supersedes(self: *const Block, other: *const Block) bool {
        if (self.modified_at.nanoseconds != other.modified_at.nanoseconds) {
            return self.modified_at.nanoseconds > other.modified_at.nanoseconds;
        }
        if (self.version != other.version) {
            return self.version > other.version;
        }
        return switch (std.mem.order(u8, self.kind, other.kind)) {
            .lt => false,
            .eq => std.mem.order(u8, self.contents, other.contents) == .gt,
            .gt => true,
        };
    }

    pub fn serialize(self: *const Block, writer: *Io.Writer) !void {
        var stringify = std.json.Stringify{ .writer = writer };
        try stringify.write(self.*);
    }

    pub fn deserialize(allocator: std.mem.Allocator, reader: *Io.Reader) !Block {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const arena_allocator = arena.allocator();

        var json_reader = std.json.Reader{
            .reader = reader,
            .scanner = .initStreaming(arena_allocator),
        };
        const leaky_block = try std.json.parseFromTokenSourceLeaky(Block, arena.allocator(), &json_reader, .{});

        return try leaky_block.dupe(allocator);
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

        // TODO: this interface sucks and is a one-off.
        // come up with a good way to represent these queries
        // which is more general than this one-off

        /// Lists Blocks which this node has seen modified after the provided date.
        /// The caller is responsible for freeing both the returned slice and the `Blocks`.
        list_since: *const fn (t: *Transaction, allocator: std.mem.Allocator, io: Io, node_modified_since: Timestamp) Error![]const Block,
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

    pub fn list_since(
        self: *Transaction,
        allocator: std.mem.Allocator,
        io: Io,
        node_modified_since: Timestamp,
    ) Error![]const Block {
        return try self.vtable.list_since(self, allocator, io, node_modified_since);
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
