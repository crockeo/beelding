const SqliteStorage = @This();

const std = @import("std");
const Io = std.Io;

const Storage = @import("../../interfaces/Storage.zig");
const UUID = @import("../../UUID.zig");
const sqlite = @import("sqlite.zig");

const BLOCK_COLUMNS = "b.id, b.sequence, b.modified_at, b.kind, b.version, b.contents";

allocator: std.mem.Allocator,
interface: Storage,
changed: Io.Condition,
connection_count: usize,
idle_connections: std.ArrayList(sqlite.Connection),
indexes: []const Storage.Index,
mutex: Io.Mutex,
path: [:0]const u8,
sequence: u64,
write_mutex: Io.Mutex,

pub fn init(allocator: std.mem.Allocator, path: []const u8, indexes: []const Storage.Index) !SqliteStorage {
    const owned_path = try allocator.dupeSentinel(u8, path, 0);
    errdefer allocator.free(owned_path);

    const owned_indexes = try allocator.dupe(Storage.Index, indexes);
    errdefer allocator.free(owned_indexes);

    var idle_connections = try std.ArrayList(sqlite.Connection).initCapacity(allocator, 1);
    errdefer idle_connections.deinit(allocator);

    const connection = try open_connection(owned_path);
    errdefer connection.close();

    try connection.execute("BEGIN IMMEDIATE");
    try create_schema(connection);
    try update_indexes(allocator, connection, owned_indexes);
    const sequence = try load_sequence(connection);
    try connection.execute("COMMIT");

    idle_connections.appendAssumeCapacity(connection);
    return .{
        .allocator = allocator,
        .interface = .{
            .vtable = &.{
                .begin = &begin,
                .wait = &wait,
            },
        },
        .changed = .init,
        .connection_count = 1,
        .idle_connections = idle_connections,
        .indexes = owned_indexes,
        .mutex = .init,
        .path = owned_path,
        .sequence = sequence,
        .write_mutex = .init,
    };
}

pub fn deinit(self: *SqliteStorage) void {
    std.debug.assert(self.idle_connections.items.len == self.connection_count);
    for (self.idle_connections.items) |connection| {
        connection.close();
    }
    self.idle_connections.deinit(self.allocator);
    self.allocator.free(self.indexes);
    self.allocator.free(self.path);
}

fn begin(s: *Storage, io: Io, mode: Storage.Transaction.Mode) Storage.Error!*Storage.Transaction {
    const self: *SqliteStorage = @fieldParentPtr("interface", s);

    const transaction = try self.allocator.create(Transaction);
    errdefer self.allocator.destroy(transaction);

    if (mode == .write) {
        try self.write_mutex.lock(io);
    }
    errdefer if (mode == .write) self.write_mutex.unlock(io);

    const connection = try self.acquire_connection(io);
    errdefer self.release_connection(io, connection);

    try connection.execute(switch (mode) {
        .read => "BEGIN",
        .write => "BEGIN IMMEDIATE",
    });
    errdefer connection.execute("ROLLBACK") catch {};

    transaction.* = .{
        .connection = connection,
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
        .sequence = switch (mode) {
            .read => 0,
            .write => try load_sequence(connection),
        },
    };
    return &transaction.interface;
}

fn wait(s: *Storage, io: Io, after: u64) Storage.Error!u64 {
    const self: *SqliteStorage = @fieldParentPtr("interface", s);

    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    while (self.sequence <= after) {
        try self.changed.wait(io, &self.mutex);
    }
    return self.sequence;
}

fn acquire_connection(self: *SqliteStorage, io: Io) Storage.Error!sqlite.Connection {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    if (self.idle_connections.pop()) |connection| {
        return connection;
    }
    try self.idle_connections.ensureTotalCapacity(self.allocator, self.connection_count + 1);
    const connection = try open_connection(self.path);
    self.connection_count += 1;
    return connection;
}

fn release_connection(self: *SqliteStorage, io: Io, connection: sqlite.Connection) void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    if (connection.is_in_transaction()) {
        connection.close();
        self.connection_count -= 1;
        return;
    }
    self.idle_connections.appendAssumeCapacity(connection);
}

fn open_connection(path: [:0]const u8) sqlite.Error!sqlite.Connection {
    const connection = try sqlite.Connection.open(path);
    errdefer connection.close();
    try connection.execute("PRAGMA journal_mode = WAL");
    try connection.execute("PRAGMA synchronous = FULL");
    return connection;
}

fn create_schema(connection: sqlite.Connection) !void {
    const version = blk: {
        const statement = try connection.prepare("PRAGMA user_version");
        defer statement.deinit();
        _ = try statement.step();
        break :blk statement.column_int(0);
    };
    switch (version) {
        0 => try connection.execute(
            \\CREATE TABLE blocks (
            \\    id          BLOB PRIMARY KEY,
            \\    sequence    BLOB NOT NULL UNIQUE,
            \\    modified_at BLOB NOT NULL,
            \\    kind        TEXT NOT NULL,
            \\    version     INTEGER NOT NULL,
            \\    contents    BLOB
            \\);
            \\
            \\CREATE TABLE indexes (
            \\    name    TEXT PRIMARY KEY,
            \\    version INTEGER NOT NULL,
            \\    kind    TEXT NOT NULL
            \\);
            \\
            \\CREATE TABLE index_entries (
            \\    index_name TEXT NOT NULL,
            \\    key        BLOB NOT NULL,
            \\    id         BLOB NOT NULL,
            \\    PRIMARY KEY (index_name, key, id)
            \\) WITHOUT ROWID;
            \\CREATE INDEX index_entries_id ON index_entries (id);
            \\
            \\CREATE TABLE locals (
            \\    key   TEXT PRIMARY KEY,
            \\    value BLOB NOT NULL
            \\);
            \\
            \\PRAGMA user_version = 1;
        ),
        1 => {},
        else => return error.UnsupportedSchema,
    }
}

fn update_indexes(
    allocator: std.mem.Allocator,
    connection: sqlite.Connection,
    indexes: []const Storage.Index,
) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    var stale = std.ArrayList([]const u8).empty;
    var is_current = try arena.allocator().alloc(bool, indexes.len);
    @memset(is_current, false);
    {
        const statement = try connection.prepare("SELECT name, version, kind FROM indexes");
        defer statement.deinit();
        while (try statement.step()) {
            const name = (try statement.column_bytes(0)).?;
            const kind = (try statement.column_bytes(2)).?;
            for (indexes, 0..) |index, i| {
                if (std.mem.eql(u8, index.name, name) and
                    std.mem.eql(u8, index.kind, kind) and
                    index.version == statement.column_int(1))
                {
                    is_current[i] = true;
                    break;
                }
            } else {
                try stale.append(arena.allocator(), try arena.allocator().dupe(u8, name));
            }
        }
    }

    for (stale.items) |name| {
        for ([_][]const u8{
            "DELETE FROM index_entries WHERE index_name = ?1",
            "DELETE FROM indexes WHERE name = ?1",
        }) |sql| {
            const statement = try connection.prepare(sql);
            defer statement.deinit();
            try statement.bind_text(1, name);
            try statement.run();
        }
    }
    for (indexes, is_current) |index, current| {
        if (!current) {
            try build_index(allocator, connection, index);
        }
    }
}

fn build_index(allocator: std.mem.Allocator, connection: sqlite.Connection, index: Storage.Index) !void {
    {
        const statement = try connection.prepare("INSERT INTO indexes (name, version, kind) VALUES (?1, ?2, ?3)");
        defer statement.deinit();
        try statement.bind_text(1, index.name);
        try statement.bind_int(2, index.version);
        try statement.bind_text(3, index.kind);
        try statement.run();
    }

    const statement = try connection.prepare(
        "SELECT " ++ BLOCK_COLUMNS ++ " FROM blocks b WHERE kind = ?1 AND contents IS NOT NULL",
    );
    defer statement.deinit();
    try statement.bind_text(1, index.kind);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    while (try statement.step()) {
        _ = arena.reset(.retain_capacity);
        const block = try read_block(arena.allocator(), statement);
        try insert_index_entry(arena.allocator(), connection, index, &block);
    }
}

fn insert_index_entry(
    arena: std.mem.Allocator,
    connection: sqlite.Connection,
    index: Storage.Index,
    block: *const Storage.Block,
) Storage.Error!void {
    if (block.contents == null or !std.mem.eql(u8, block.kind, index.kind)) {
        return;
    }
    const key = try index.key(arena, block) orelse return;

    const statement = try connection.prepare("INSERT INTO index_entries (index_name, key, id) VALUES (?1, ?2, ?3)");
    defer statement.deinit();
    try statement.bind_text(1, index.name);
    try statement.bind_blob(2, key);
    try statement.bind_blob(3, &block.id.as_bytes());
    try statement.run();
}

fn load_sequence(connection: sqlite.Connection) sqlite.Error!u64 {
    const statement = try connection.prepare("SELECT max(sequence) FROM blocks");
    defer statement.deinit();
    _ = try statement.step();
    const sequence = try statement.column_bytes(0) orelse return 0;
    return std.mem.readInt(u64, sequence[0..8], .big);
}

fn read_block(arena: std.mem.Allocator, statement: sqlite.Statement) sqlite.Error!Storage.Block {
    return .{
        .id = .from_bytes((try statement.column_bytes(0)).?[0..16].*),
        .modified_at = decode_timestamp((try statement.column_bytes(2)).?[0..12].*),
        .kind = try arena.dupe(u8, (try statement.column_bytes(3)).?),
        .version = @intCast(statement.column_int(4)),
        .contents = if (try statement.column_bytes(5)) |contents| try arena.dupe(u8, contents) else null,
    };
}

fn encode_timestamp(timestamp: Io.Timestamp) [12]u8 {
    var bytes: [12]u8 = undefined;
    std.mem.writeInt(i96, &bytes, timestamp.nanoseconds ^ std.math.minInt(i96), .big);
    return bytes;
}

fn decode_timestamp(bytes: [12]u8) Io.Timestamp {
    return .{ .nanoseconds = std.mem.readInt(i96, &bytes, .big) ^ std.math.minInt(i96) };
}

const Transaction = struct {
    connection: sqlite.Connection,
    interface: Storage.Transaction,
    mode: Storage.Transaction.Mode,
    parent: *SqliteStorage,
    sequence: u64,

    fn get(
        t: *Storage.Transaction,
        arena: std.mem.Allocator,
        io: Io,
        ids: []const UUID,
    ) Storage.Error![]const Storage.Entry {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);

        const statement = try self.prepare("SELECT " ++ BLOCK_COLUMNS ++ ", b.sequence FROM blocks b WHERE b.id = ?1");
        defer statement.deinit();

        var entries = std.ArrayList(Storage.Entry).empty;
        for (ids) |id| {
            const id_bytes = id.as_bytes();
            try statement.bind_blob(1, &id_bytes);
            if (try statement.step()) {
                try entries.append(arena, try read_entry(arena, statement));
            }
            try statement.run();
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

        var sql = std.ArrayList(u8).empty;
        defer sql.deinit(self.parent.allocator);
        const Columns = struct { key: []const u8, id: []const u8 };
        const columns: Columns = if (q.index) |name| blk: {
            if (!self.has_index(name)) {
                return error.UnknownIndex;
            }
            try sql.appendSlice(self.parent.allocator, "SELECT " ++ BLOCK_COLUMNS ++ ", e.key FROM index_entries e CROSS JOIN blocks b ON b.id = e.id WHERE e.index_name = ?1");
            break :blk .{ .key = "e.key", .id = "e.id" };
        } else blk: {
            try sql.appendSlice(self.parent.allocator, "SELECT " ++ BLOCK_COLUMNS ++ ", b.sequence FROM blocks b WHERE ?1 IS NULL");
            break :blk .{ .key = "b.sequence", .id = "b.id" };
        };

        if (q.from != null) {
            try sql.print(self.parent.allocator, " AND {s} >= ?2", .{columns.key});
        }
        if (q.to != null) {
            try sql.print(self.parent.allocator, " AND {s} < ?3", .{columns.key});
        }
        if (q.after != null) {
            try sql.print(self.parent.allocator, " AND ({s}, {s}) {s} (?4, ?5)", .{
                columns.key,
                columns.id,
                switch (q.order) {
                    .ascending => ">",
                    .descending => "<",
                },
            });
        }
        const direction = switch (q.order) {
            .ascending => "ASC",
            .descending => "DESC",
        };
        try sql.print(self.parent.allocator, " ORDER BY {s} {s}, {s} {s} LIMIT ?6", .{
            columns.key,
            direction,
            columns.id,
            direction,
        });

        const statement = try self.prepare(sql.items);
        defer statement.deinit();
        if (q.index) |name| {
            try statement.bind_text(1, name);
        }
        if (q.from) |from| {
            try statement.bind_blob(2, from);
        }
        if (q.to) |to| {
            try statement.bind_blob(3, to);
        }
        const after_id = if (q.after) |after| after.id.as_bytes() else undefined;
        if (q.after) |after| {
            try statement.bind_blob(4, after.key);
            try statement.bind_blob(5, &after_id);
        }
        try statement.bind_int(6, if (q.limit) |limit| std.math.cast(i64, limit) orelse -1 else -1);

        var entries = std.ArrayList(Storage.Entry).empty;
        while (try statement.step()) {
            try entries.append(arena, try read_entry(arena, statement));
        }
        return try entries.toOwnedSlice(arena);
    }

    fn set(t: *Storage.Transaction, io: Io, blocks: []const Storage.Block) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        std.debug.assert(self.mode == .write);

        const upsert = try self.prepare(
            \\INSERT INTO blocks (id, sequence, modified_at, kind, version, contents)
            \\VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            \\ON CONFLICT (id) DO UPDATE SET
            \\    sequence = excluded.sequence,
            \\    modified_at = excluded.modified_at,
            \\    kind = excluded.kind,
            \\    version = excluded.version,
            \\    contents = excluded.contents
        );
        defer upsert.deinit();

        const clear_index_entries = try self.prepare("DELETE FROM index_entries WHERE id = ?1");
        defer clear_index_entries.deinit();

        var arena = std.heap.ArenaAllocator.init(self.parent.allocator);
        defer arena.deinit();
        for (blocks) |*block| {
            _ = arena.reset(.retain_capacity);
            self.sequence += 1;

            const id = block.id.as_bytes();
            const modified_at = encode_timestamp(block.modified_at);
            const sequence = Storage.sequence_key(self.sequence);
            try upsert.bind_blob(1, &id);
            try upsert.bind_blob(2, &sequence);
            try upsert.bind_blob(3, &modified_at);
            try upsert.bind_text(4, block.kind);
            try upsert.bind_int(5, block.version);
            if (block.contents) |contents| {
                try upsert.bind_blob(6, contents);
            } else {
                try upsert.bind_null(6);
            }
            try upsert.run();

            try clear_index_entries.bind_blob(1, &id);
            try clear_index_entries.run();
            for (self.parent.indexes) |index| {
                try insert_index_entry(arena.allocator(), self.connection, index, block);
            }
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

        const statement = try self.prepare("SELECT value FROM locals WHERE key = ?1");
        defer statement.deinit();
        try statement.bind_text(1, key);
        if (!try statement.step()) {
            return null;
        }
        return try arena.dupe(u8, (try statement.column_bytes(0)).?);
    }

    fn set_local(t: *Storage.Transaction, io: Io, key: []const u8, value: []const u8) Storage.Error!void {
        _ = io;
        const self: *Transaction = @fieldParentPtr("interface", t);
        std.debug.assert(self.mode == .write);

        const statement = try self.prepare(
            \\INSERT INTO locals (key, value) VALUES (?1, ?2)
            \\ON CONFLICT (key) DO UPDATE SET value = excluded.value
        );
        defer statement.deinit();
        try statement.bind_text(1, key);
        try statement.bind_blob(2, value);
        try statement.run();
    }

    fn commit(t: *Storage.Transaction, io: Io) Storage.Error!void {
        const self: *Transaction = @fieldParentPtr("interface", t);
        const parent = self.parent;
        try self.check_open();
        try self.connection.execute("COMMIT");

        if (self.sequence > 0) {
            parent.mutex.lockUncancelable(io);
            defer parent.mutex.unlock(io);
            if (self.sequence > parent.sequence) {
                parent.sequence = self.sequence;
                parent.changed.broadcast(io);
            }
        }
        self.release(io);
    }

    fn rollback(t: *Storage.Transaction, io: Io) void {
        const self: *Transaction = @fieldParentPtr("interface", t);
        if (self.connection.is_in_transaction()) {
            self.connection.execute("ROLLBACK") catch {};
        }
        self.release(io);
    }

    fn deinit(t: *Storage.Transaction) void {
        const self: *Transaction = @fieldParentPtr("interface", t);
        self.parent.allocator.destroy(self);
    }

    fn release(self: *Transaction, io: Io) void {
        self.parent.release_connection(io, self.connection);
        if (self.mode == .write) {
            self.parent.write_mutex.unlock(io);
        }
    }

    fn prepare(self: *const Transaction, sql: []const u8) sqlite.Error!sqlite.Statement {
        try self.check_open();
        return try self.connection.prepare(sql);
    }

    fn check_open(self: *const Transaction) sqlite.Error!void {
        if (!self.connection.is_in_transaction()) {
            std.log.err("SQLite already rolled back this transaction after an earlier failure", .{});
            return error.StorageFailed;
        }
    }

    fn has_index(self: *const Transaction, name: []const u8) bool {
        for (self.parent.indexes) |index| {
            if (std.mem.eql(u8, index.name, name)) return true;
        }
        return false;
    }

    fn read_entry(arena: std.mem.Allocator, statement: sqlite.Statement) sqlite.Error!Storage.Entry {
        return .{
            .block = try read_block(arena, statement),
            .sequence = std.mem.readInt(u64, (try statement.column_bytes(1)).?[0..8], .big),
            .key = try arena.dupe(u8, (try statement.column_bytes(6)).?),
        };
    }
};

test "storage test suite" {
    const test_suite = @import("test_suite.zig");

    const SqliteHarness = struct {
        interface: test_suite.Harness = .{
            .vtable = &.{ .open = open, .close = close, .reset = reset },
            .is_persistent = true,
        },
        directory: std.testing.TmpDir,
        storage: SqliteStorage = undefined,

        fn open(
            h: *test_suite.Harness,
            allocator: std.mem.Allocator,
            _: Io,
            indexes: []const Storage.Index,
        ) anyerror!*Storage {
            const self: *@This() = @fieldParentPtr("interface", h);
            var buffer: [256]u8 = undefined;
            const path = try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}/test.db", .{&self.directory.sub_path});
            self.storage = try .init(allocator, path, indexes);
            return &self.storage.interface;
        }

        fn close(h: *test_suite.Harness, _: Io) void {
            const self: *@This() = @fieldParentPtr("interface", h);
            self.storage.deinit();
        }

        fn reset(h: *test_suite.Harness, io: Io) anyerror!void {
            const self: *@This() = @fieldParentPtr("interface", h);
            for ([_][]const u8{ "test.db", "test.db-wal", "test.db-shm" }) |name| {
                self.directory.dir.deleteFile(io, name) catch |err| {
                    if (err != error.FileNotFound) return err;
                };
            }
        }
    };

    var harness = SqliteHarness{ .directory = std.testing.tmpDir(.{}) };
    defer harness.directory.cleanup();
    try test_suite.run(std.testing.allocator, std.testing.io, &harness.interface);
}
