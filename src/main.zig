const std = @import("std");
const Io = std.Io;

const constants = @import("constants.zig");
const discovery = @import("discovery.zig");
const UUID = @import("UUID.zig");
const StaticPeerProvider = @import("discovery/StaticPeerProvider.zig");
const TailscalePeerProvider = @import("discovery/TailscalePeerProvider.zig");

pub fn main(init: std.process.Init) !void {
    const node_id = UUID.v7(init.io);
    std.log.info("Our node ID: {s}", .{node_id.as_string()});

    var static_peer_provider = blk: {
        const broadcast_addr = Io.net.IpAddress{ .ip4 = Io.net.Ip4Address{
            .bytes = .{ 255, 255, 255, 255 },
            .port = constants.DISCOVERY_PORT,
        } };
        break :blk StaticPeerProvider{ .ips = &.{broadcast_addr} };
    };
    var tailscale_peer_provider = try TailscalePeerProvider.init(init.gpa, init.io);
    defer tailscale_peer_provider.deinit();

    const peer_providers = &.{
        &static_peer_provider.peer_provider,
        &tailscale_peer_provider.peer_provider,
    };

    var disc = try discovery.Discovery.init(init.gpa, init.io, node_id, peer_providers);
    defer disc.deinit();

    while (true) {
        const peers = try disc.peers(init.gpa);
        defer init.gpa.free(peers);

        std.log.info("--- Peers", .{});
        for (peers) |peer_node_id| {
            std.log.info("Connected to: {s}", .{peer_node_id.as_string()});
        }
        std.log.info("--- End Peers", .{});
        try std.Io.sleep(init.io, std.Io.Duration.fromSeconds(1), std.Io.Clock.awake);
    }
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
}
