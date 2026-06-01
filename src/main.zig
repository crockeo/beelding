const std = @import("std");
const Io = std.Io;

const discovery = @import("discovery.zig");
const tailscale = @import("tailscale.zig");

pub fn main(init: std.process.Init) !void {
    // TODO: clean this up. mostly just did this to see if i could have this kind of representation.
    // would much rather have this be managed by some struct
    var is_managed: bool = undefined;
    var tailscale_peers: []const Io.net.IpAddress = undefined;
    is_managed, tailscale_peers = blk: {
        const peers = tailscale.discover_tailscale_peers(init.gpa, init.io) catch {
            break :blk .{ false, &.{} };
        };
        break :blk .{ true, peers };
    };
    defer {
        if (is_managed) {
            init.gpa.free(tailscale_peers);
        }
    }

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
