const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const constants = @import("constants.zig");
const discovery = @import("discovery.zig");
const UUID = @import("UUID.zig");
const Profile = @import("Profile.zig");
const StaticPeerProvider = @import("discovery/StaticPeerProvider.zig");
const TailscalePeerProvider = @import("discovery/TailscalePeerProvider.zig");

pub fn main(init: std.process.Init) !void {
    var config = try Config.load_default(init.gpa, init.io, init.environ_map);
    defer config.deinit(init.gpa);

    const profile = try Profile.load_or_generate(init.io, config);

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

    var disc = try discovery.Discovery.init(
        init.gpa,
        init.io,
        config,
        profile,
        peer_providers,
    );
    defer disc.deinit();

    while (true) {
        const peers = try disc.peers(init.gpa);
        defer init.gpa.free(peers);

        std.log.info("--- Peers", .{});
        for (peers) |peer_public_key| {
            std.log.info("Connected to: {any}", .{peer_public_key.bytes});
        }
        std.log.info("--- End Peers", .{});
        try std.Io.sleep(init.io, std.Io.Duration.fromSeconds(1), std.Io.Clock.awake);
    }
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
