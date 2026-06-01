const std = @import("std");
const Io = std.Io;

const discovery = @import("discovery.zig");
const tailscale = @import("tailscale.zig");

pub fn main(init: std.process.Init) !void {
    const tailscale_peers = try tailscale.discover_tailscale_peers(init.gpa, init.io);
    defer init.gpa.free(tailscale_peers);

    const node_id = blk: {
        var buf: [16]u8 = undefined;
        std.Io.random(init.io, &buf);
        break :blk discovery.NodeID.from_buf(&buf);
    };

    var disc = try discovery.Discovery.init(init.gpa, init.io, node_id, tailscale_peers);
    defer disc.deinit();

    while (true) {
        const peers = try disc.peers(init.gpa);
        defer init.gpa.free(peers);

        std.log.info("--- Peers", .{});
        for (peers) |peer_node_id| {
            std.log.info("Connected to: {}", .{peer_node_id.uuid6});
        }
        std.log.info("--- End Peers", .{});
        try std.Io.sleep(init.io, std.Io.Duration.fromSeconds(1), std.Io.Clock.awake);
    }
}
