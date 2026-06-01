const PeerProvider = @This();

const std = @import("std");
const Io = std.Io;

vtable: *const VTable,

pub const Error = error{
    PeerLookupFailed,
};

pub const VTable = struct {
    /// Fetches a list of IP addresses that we expect could be valid peers for this device.
    peers: *const fn (p: *PeerProvider, allocator: std.mem.Allocator) Error![]const Io.net.IpAddress,
};

pub fn peers(p: *PeerProvider, allocator: std.mem.Allocator) Error![]const Io.net.IpAddress {
    return p.vtable.peers(p, allocator);
}
