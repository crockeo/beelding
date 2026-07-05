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
    try run(init.gpa, init.io, config);
}

fn run(allocator: std.mem.Allocator, io: Io, config: Config) !void {
    const profile = try Profile.load_or_generate(io, config);

    const addr = Io.net.IpAddress{ .ip4 = .{
        .bytes = [4]u8{ 0, 0, 0, 0 },
        .port = config.ip_port_config.discovery_port_ingress,
    } };
    var socket = try addr.bind(io, .{
        .allow_broadcast = true,
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(io);

    var multicast_broadcaster = MulticastBroadcaster.init(config, profile, socket);
    var tailscale_broadcaster = try TailscaleBroadcaster.init(
        allocator,
        io,
        config,
        profile,
        socket,
    );
    defer tailscale_broadcaster.deinit();

    var udp_listener = UdpListener.init(allocator, socket);

    var discovery = try Discovery.init(
        allocator,
        io,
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

    var storage = MemoryStorage.init(allocator);
    defer storage.deinit();

    var tcp_sync_server = try TcpSyncServer.init(
        allocator,
        io,
        config,
        profile,
        &storage.interface,
    );
    defer tcp_sync_server.deinit(io);

    while (true) {
        const peers = try discovery.peers(allocator);
        defer allocator.free(peers);

        std.log.info("Syncing with {d} peer(s)...", .{peers.len});
        for (peers) |peer| {
            std.log.info("Syncing with {s}", .{peer.public_key.bytes});

            var stream = try peer.dial(allocator, io);
            defer stream.close(io);
            try sync.sync(
                allocator,
                io,
                config,
                profile,
                &storage.interface,
                stream.reader,
                stream.writer,
            );
        }
        try io.sleep(.fromSeconds(1), .cpu_thread);
    }
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
