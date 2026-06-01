const StaticPeerProvider = @This();

const std = @import("std");
const Io = std.Io;

const PeerProvider = @import("PeerProvider.zig");

peer_provider: PeerProvider = .{
    .vtable = &.{ .peers = StaticPeerProvider.peers },
},

ips: []const Io.net.IpAddress,

fn peers(p: *PeerProvider, allocator: std.mem.Allocator) PeerProvider.Error![]const Io.net.IpAddress {
    const self: *const StaticPeerProvider = @fieldParentPtr("peer_provider", p);
    return allocator.dupe(Io.net.IpAddress, self.ips) catch {
        return PeerProvider.Error.PeerLookupFailed;
    };
}
