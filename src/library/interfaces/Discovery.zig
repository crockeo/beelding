const Discovery = @This();

const std = @import("std");
const Io = std.Io;

vtable: *const VTable,

pub const Error = anyerror;

pub const VTable = struct {
    announce: *const fn (d: *Discovery, io: Io, announcement: []const u8) Error!void,
    receive: *const fn (d: *Discovery, allocator: std.mem.Allocator, io: Io) Error!Received,
};

pub fn announce(self: *Discovery, io: Io, announcement: []const u8) Error!void {
    return self.vtable.announce(self, io, announcement);
}

pub fn receive(self: *Discovery, allocator: std.mem.Allocator, io: Io) Error!Received {
    return self.vtable.receive(self, allocator, io);
}

pub const Received = struct {
    announcement: []const u8,
    source: ?Io.net.IpAddress,
};
