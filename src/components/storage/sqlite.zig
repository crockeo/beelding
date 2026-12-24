const std = @import("std");

pub const Error = std.mem.Allocator.Error || error{StorageFailed};

pub const Connection = struct {
    handle: *Handle,

    pub fn open(path: [:0]const u8) Error!Connection {
        var maybe_handle: ?*Handle = null;
        const result = sqlite3_open(path, &maybe_handle);
        const handle = maybe_handle orelse return error.OutOfMemory;
        errdefer _ = sqlite3_close_v2(handle);

        const self = Connection{ .handle = handle };
        try self.check(result);
        try self.check(sqlite3_busy_timeout(handle, 5000));
        return self;
    }

    pub fn close(self: Connection) void {
        _ = sqlite3_close_v2(self.handle);
    }

    pub fn execute(self: Connection, sql: [:0]const u8) Error!void {
        try self.check(sqlite3_exec(self.handle, sql, null, null, null));
    }

    pub fn prepare(self: Connection, sql: []const u8) Error!Statement {
        var handle: ?*Statement.Handle = null;
        try self.check(sqlite3_prepare_v2(self.handle, sql.ptr, @intCast(sql.len), &handle, null));
        return .{ .connection = self, .handle = handle.? };
    }

    pub fn is_in_transaction(self: Connection) bool {
        return sqlite3_get_autocommit(self.handle) == 0;
    }

    fn check(self: Connection, result: Result) Error!void {
        switch (result) {
            .ok, .row, .done => {},
            .out_of_memory => return error.OutOfMemory,
            else => {
                std.log.err("SQLite failed with code {d}: {s}", .{ @intFromEnum(result), sqlite3_errmsg(self.handle) });
                return error.StorageFailed;
            },
        }
    }

    const Handle = opaque {};
};

pub const Statement = struct {
    connection: Connection,
    handle: *Handle,

    pub fn deinit(self: Statement) void {
        _ = sqlite3_finalize(self.handle);
    }

    pub fn bind_blob(self: Statement, index: c_int, value: []const u8) Error!void {
        try self.connection.check(sqlite3_bind_blob64(self.handle, index, value.ptr, value.len, null));
    }

    pub fn bind_text(self: Statement, index: c_int, value: []const u8) Error!void {
        try self.connection.check(sqlite3_bind_text(self.handle, index, value.ptr, @intCast(value.len), null));
    }

    pub fn bind_int(self: Statement, index: c_int, value: i64) Error!void {
        try self.connection.check(sqlite3_bind_int64(self.handle, index, value));
    }

    pub fn bind_null(self: Statement, index: c_int) Error!void {
        try self.connection.check(sqlite3_bind_null(self.handle, index));
    }

    pub fn step(self: Statement) Error!bool {
        const result = sqlite3_step(self.handle);
        try self.connection.check(result);
        return result == .row;
    }

    pub fn run(self: Statement) Error!void {
        while (try self.step()) {}
        try self.connection.check(sqlite3_reset(self.handle));
    }

    pub fn column_bytes(self: Statement, index: c_int) Error!?[]const u8 {
        if (sqlite3_column_type(self.handle, index) == .null) {
            return null;
        }
        const bytes = sqlite3_column_blob(self.handle, index);
        const len: usize = @intCast(sqlite3_column_bytes(self.handle, index));
        if (len == 0) {
            return "";
        }
        return (bytes orelse return error.OutOfMemory)[0..len];
    }

    pub fn column_int(self: Statement, index: c_int) i64 {
        return sqlite3_column_int64(self.handle, index);
    }

    const Handle = opaque {};
};

const ColumnType = enum(c_int) {
    null = 5,
    _,
};

const Result = enum(c_int) {
    ok = 0,
    out_of_memory = 7,
    row = 100,
    done = 101,
    _,
};

extern fn sqlite3_open(path: [*:0]const u8, connection: *?*Connection.Handle) Result;
extern fn sqlite3_close_v2(connection: *Connection.Handle) Result;
extern fn sqlite3_busy_timeout(connection: *Connection.Handle, milliseconds: c_int) Result;
extern fn sqlite3_errmsg(connection: *Connection.Handle) [*:0]const u8;
extern fn sqlite3_exec(connection: *Connection.Handle, sql: [*:0]const u8, callback: ?*const anyopaque, context: ?*anyopaque, message: ?*[*:0]u8) Result;
extern fn sqlite3_get_autocommit(connection: *Connection.Handle) c_int;
extern fn sqlite3_prepare_v2(connection: *Connection.Handle, sql: [*]const u8, len: c_int, statement: *?*Statement.Handle, tail: ?*[*]const u8) Result;
extern fn sqlite3_finalize(statement: *Statement.Handle) Result;
extern fn sqlite3_reset(statement: *Statement.Handle) Result;
extern fn sqlite3_step(statement: *Statement.Handle) Result;
extern fn sqlite3_bind_blob64(statement: *Statement.Handle, index: c_int, value: [*]const u8, len: u64, destructor: ?*const anyopaque) Result;
extern fn sqlite3_bind_int64(statement: *Statement.Handle, index: c_int, value: i64) Result;
extern fn sqlite3_bind_null(statement: *Statement.Handle, index: c_int) Result;
extern fn sqlite3_bind_text(statement: *Statement.Handle, index: c_int, value: [*]const u8, len: c_int, destructor: ?*const anyopaque) Result;
extern fn sqlite3_column_blob(statement: *Statement.Handle, index: c_int) ?[*]const u8;
extern fn sqlite3_column_bytes(statement: *Statement.Handle, index: c_int) c_int;
extern fn sqlite3_column_int64(statement: *Statement.Handle, index: c_int) i64;
extern fn sqlite3_column_type(statement: *Statement.Handle, index: c_int) ColumnType;
