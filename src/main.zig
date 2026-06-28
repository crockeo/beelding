const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const MemoryStorage = @import("storage/MemoryStorage.zig");
const Profile = @import("Profile.zig");
const StaticPeerProvider = @import("discovery/StaticPeerProvider.zig");
const TailscalePeerProvider = @import("discovery/TailscalePeerProvider.zig");
const UUID = @import("UUID.zig");
const constants = @import("constants.zig");
const discovery = @import("discovery.zig");
const sync = @import("sync.zig");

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

    var storage = MemoryStorage.init(init.gpa);
    defer storage.deinit();

    while (true) {
        const peers = try disc.peers(init.gpa);
        defer init.gpa.free(peers);

        for (peers) |peer_public_key| {
            const stream = disc.dial(init.io, peer_public_key) catch |err| {
                std.log.err("Unable to dial peer: {}", .{err});
                continue;
            };
            defer stream.close(init.io);

            var read_buf: [8192]u8 = undefined;
            var reader = stream.reader(init.io, &read_buf);

            var write_buf: [8192]u8 = undefined;
            var writer = stream.writer(init.io, &write_buf);

            try sync.sync(
                init.gpa,
                init.io,
                config,
                profile,
                &storage.interface,
                &reader.interface,
                &writer.interface,
            );
        }
    }
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("base32.zig"));
    std.testing.refAllDecls(@import("iroh.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
