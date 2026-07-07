const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const Discovery = @import("Discovery.zig");
const MemoryStorage = @import("storage/MemoryStorage.zig");
const MulticastBroadcaster = @import("discovery/MulticastBroadcaster.zig");
const Profile = @import("Profile.zig");
const TailscaleBroadcaster = @import("discovery/TailscaleBroadcaster.zig");
const TcpSyncClient = @import("TcpSyncClient.zig");
const TcpSyncServer = @import("TcpSyncServer.zig");
const UUID = @import("UUID.zig");
const UdpListener = @import("discovery/UdpListener.zig");
const sync = @import("sync.zig");

const GetOperation = struct { key: UUID };
const SetOperation = struct { key: UUID, contents: []const u8 };

const Operation = union(enum) {
    get: GetOperation,
    set: SetOperation,
};

pub fn main(init: std.process.Init) !void {
    var config =
        if (init.environ_map.get("BEELDING_CONFIG_PATH")) |config_path|
            try Config.load(init.gpa, init.io, config_path)
        else
            try Config.load_default(init.gpa, init.io, init.environ_map);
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

    var tcp_sync_client = try TcpSyncClient.init(
        init.gpa,
        init.io,
        profile,
        discovery,
        &storage.interface,
    );
    defer tcp_sync_client.deinit();

    var tcp_sync_server = try TcpSyncServer.init(
        init.gpa,
        init.io,
        config,
        profile,
        &storage.interface,
    );
    defer tcp_sync_server.deinit(init.io);

    var stdin = Io.File.stdin();
    defer stdin.close(init.io);

    var read_buf: [8192]u8 = undefined;
    var reader = stdin.reader(init.io, &read_buf);

    while (true) {
        const line = try reader.interface.takeSentinel('\n');

        var arena = std.heap.ArenaAllocator.init(init.gpa);
        defer arena.deinit();

        const operation = std.json.parseFromSliceLeaky(Operation, arena.allocator(), line, .{}) catch |err| {
            std.log.err("Failed to parse jsonl: {}", .{err});
            continue;
        };
        switch (operation) {
            .get => |get| {
                std.log.info("get {}", .{get});
            },
            .set => |set| {
                std.log.info("set {}", .{set});
            },
        }
    }
}

test "ref all" {
    _ = @import("Buffer.zig");
    _ = @import("sync.zig");
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
