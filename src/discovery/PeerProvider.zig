const PeerProvider = @This();

const std = @import("std");
const Io = std.Io;

vtable: *const VTable,

pub const Error = error{
    OutOfMemory,
    PeerLookupFailed,
} || Io.Cancelable;

pub const VTable = struct {
    /// Fetches a list of IP addresses that we expect could be valid peers for this device.
    ///
    /// The caller owns the returned slice, and must free it with the same allocator.
    peers: *const fn (p: *PeerProvider, allocator: std.mem.Allocator) Error![]const Io.net.IpAddress,
};

pub fn peers(p: *PeerProvider, allocator: std.mem.Allocator) Error![]const Io.net.IpAddress {
    return p.vtable.peers(p, allocator);
}
