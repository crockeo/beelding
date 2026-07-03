const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const Discovery = @import("Discovery.zig");
const MemoryStorage = @import("storage/MemoryStorage.zig");
const MulticastBroadcaster = @import("discovery/MulticastBroadcaster.zig");
const Profile = @import("Profile.zig");
const TailscaleBroadcaster = @import("discovery/TailscaleBroadcaster.zig");
const UUID = @import("UUID.zig");
const constants = @import("constants.zig");
const sync = @import("sync.zig");

pub fn main(init: std.process.Init) !void {
    var config = try Config.load_default(init.gpa, init.io, init.environ_map);
    defer config.deinit(init.gpa);

    const profile = try Profile.load_or_generate(init.io, config);

    const addr = Io.net.IpAddress{ .ip4 = .{
        .bytes = [4]u8{ 0, 0, 0, 0 },
        .port = constants.DISCOVERY_PORT,
    } };
    var socket = try addr.bind(init.io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(init.io);

    const multicast_broadcaster = MulticastBroadcaster.init(profile, socket);
    const tailscale_broadcaster = try TailscaleBroadcaster.init(init.gpa, init.io, profile, socket);
    defer tailscale_broadcaster.deinit();

    var discovery = try Discovery.init(
        init.gpa,
        init.io,
        config,
        profile,
        &.{
            &multicast_broadcaster.interface,
            &tailscale_broadcaster.interface,
        },
        &.{},
    );
    defer discovery.deinit();

    var storage = MemoryStorage.init(init.gpa);
    defer storage.deinit();

    while (true) {
        const peers = try discovery.peers(init.gpa);
        defer init.gpa.free(peers);
        for (peers) |peer| {
            var stream = try peer.dial(init.io);
            defer stream.close(init.io);
            try sync.sync(
                init.gpa,
                init.io,
                config,
                profile,
                &storage.interface,
                stream.reader,
                stream.writer,
            );
        }
    }

    // var static_peer_provider = blk: {
    //     const broadcast_addr = Io.net.IpAddress{ .ip4 = Io.net.Ip4Address{
    //         .bytes = .{ 255, 255, 255, 255 },
    //         .port = constants.DISCOVERY_PORT,
    //     } };
    //     break :blk StaticPeerProvider{ .ips = &.{broadcast_addr} };
    // };
    // var tailscale_peer_provider = try TailscalePeerProvider.init(init.gpa, init.io);
    // defer tailscale_peer_provider.deinit();
    //
    // const peer_providers = &.{
    //     &static_peer_provider.peer_provider,
    //     &tailscale_peer_provider.peer_provider,
    // };
    //
    // var disc = try discovery.Discovery.init(
    //     init.gpa,
    //     init.io,
    //     config,
    //     profile,
    //     peer_providers,
    // );
    // defer disc.deinit();
    //
    //
    // while (true) {
    //     const peers = try disc.peers(init.gpa);
    //     defer init.gpa.free(peers);
    //
    //     for (peers) |peer_public_key| {
    //         const stream = disc.dial(init.io, peer_public_key) catch |err| {
    //             std.log.err("Unable to dial peer: {}", .{err});
    //             continue;
    //         };
    //         defer stream.close(init.io);
    //
    //         var read_buf: [8192]u8 = undefined;
    //         var reader = stream.reader(init.io, &read_buf);
    //
    //         var write_buf: [8192]u8 = undefined;
    //         var writer = stream.writer(init.io, &write_buf);
    //
    //         try sync.sync(
    //             init.gpa,
    //             init.io,
    //             config,
    //             profile,
    //             &storage.interface,
    //             &reader.interface,
    //             &writer.interface,
    //         );
    //     }
    // }
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
