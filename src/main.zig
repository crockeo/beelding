const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const Discovery = @import("Discovery.zig");
const MemoryStorage = @import("storage/MemoryStorage.zig");
const MulticastBroadcaster = @import("discovery/MulticastBroadcaster.zig");
const Profile = @import("Profile.zig");
const TailscaleBroadcaster = @import("discovery/TailscaleBroadcaster.zig");
const TcpSyncServer = @import("TcpSyncServer.zig");
const UUID = @import("UUID.zig");
const UdpListener = @import("discovery/UdpListener.zig");
const sync = @import("sync.zig");

pub fn main(init: std.process.Init) !void {
    var config = try Config.load_default(init.gpa, init.io, init.environ_map);
    defer config.deinit(init.gpa);

    const profile = try Profile.load_or_generate(init.io, config);

    const addr = Io.net.IpAddress{ .ip4 = .{
        .bytes = [4]u8{ 0, 0, 0, 0 },
        .port = config.ip_port_config.discovery_port_ingress,
    } };
    var socket = try addr.bind(init.io, .{
        .allow_broadcast = true,
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(init.io);

    var multicast_broadcaster = MulticastBroadcaster.init(config, profile, socket);
    var tailscale_broadcaster = try TailscaleBroadcaster.init(
        init.gpa,
        init.io,
        config,
        profile,
        socket,
    );
    defer tailscale_broadcaster.deinit();

    var udp_listener = UdpListener.init(init.gpa, socket);

    var discovery = try Discovery.init(
        init.gpa,
        init.io,
        config,
        profile,
        &.{
            &multicast_broadcaster.interface,
            &tailscale_broadcaster.interface,
        },
        &.{
            &udp_listener.interface,
        },
    );
    defer discovery.deinit();

    var storage = MemoryStorage.init(init.gpa);
    defer storage.deinit();

    var tcp_sync_server = try TcpSyncServer.init(
        init.gpa,
        init.io,
        config,
        profile,
        &storage.interface,
    );
    defer tcp_sync_server.deinit(init.io);

    while (true) {
        const peers = try discovery.peers(init.gpa);
        defer init.gpa.free(peers);

        std.log.info("Syncing with {d} peer(s)...", .{peers.len});
        for (peers) |peer| {
            std.log.info("Syncing with {s}", .{peer.public_key.bytes});

            var stream = try peer.dial(init.gpa, init.io);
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
        try init.io.sleep(.fromSeconds(1), .cpu_thread);
    }
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
