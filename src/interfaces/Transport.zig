const Transport = @This();

const std = @import("std");
const Io = std.Io;

const Sync = @import("Sync.zig");

vtable: *const VTable,

pub const Error = anyerror;

pub const VTable = struct {
    definition: *const fn (t: *Transport) Sync.Definition,
    dial: *const fn (t: *Transport, allocator: std.mem.Allocator, io: Io, peer: Sync.Peer) Error!*Connection,
    accept: *const fn (t: *Transport, allocator: std.mem.Allocator, io: Io) Error!*Connection,
};

pub fn definition(self: *Transport) Sync.Definition {
    return self.vtable.definition(self);
}

pub fn dial(self: *Transport, allocator: std.mem.Allocator, io: Io, peer: Sync.Peer) Error!*Connection {
    return self.vtable.dial(self, allocator, io, peer);
}

pub fn accept(self: *Transport, allocator: std.mem.Allocator, io: Io) Error!*Connection {
    return self.vtable.accept(self, allocator, io);
}

pub const Connection = struct {
    vtable: *const Connection.VTable,
    reader: *Io.Reader,
    writer: *Io.Writer,

    pub const VTable = struct {
        close: *const fn (c: *Connection, io: Io) void,
    };

    pub fn close(self: *Connection, io: Io) void {
        self.vtable.close(self, io);
    }
};
