const Transport = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

direction: Direction,
id: []const u8,
vtable: *const VTable,

pub const Error = anyerror;

pub const VTable = struct {
    params: *const fn (t: *Transport) ?[]const u8,
    dial: *const fn (t: *Transport, allocator: std.mem.Allocator, io: Io, peer: ?Peer) Error!*Connection,
    accept: *const fn (t: *Transport, allocator: std.mem.Allocator, io: Io) Error!*Connection,
};

pub fn params(self: *Transport) ?[]const u8 {
    return self.vtable.params(self);
}

pub fn dial(self: *Transport, allocator: std.mem.Allocator, io: Io, peer: ?Peer) Error!*Connection {
    return self.vtable.dial(self, allocator, io, peer);
}

pub fn accept(self: *Transport, allocator: std.mem.Allocator, io: Io) Error!*Connection {
    return self.vtable.accept(self, allocator, io);
}

pub const Direction = enum {
    both,
    dial,
    listen,
};

pub const Definition = struct {
    id: []const u8,
    params: []const u8,
};

pub const Peer = struct {
    public_key: Ed25519.PublicKey,
    params: []const u8,
    source: ?Io.net.IpAddress,
};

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
