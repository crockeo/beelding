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
    _ = profile;

    std.debug.print("{s}\n{s}\n", .{ config.private_key_path, config.public_key_path });

    const node_id = try load_node_id(init.io);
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

fn load_node_id(io: Io) !UUID {
    const cwd = Io.Dir.cwd();
    blk: {
        var file = cwd.openFile(io, ".node-id", .{ .mode = .read_only }) catch |err| {
            if (err == Io.File.OpenError.FileNotFound) {
                break :blk;
            }
            return err;
        };
        defer file.close(io);

        var read_buf: [UUID.SIZE]u8 = undefined;
        var reader = file.reader(io, &read_buf);
        const bytes = (try reader.interface.take(UUID.SIZE))[0..UUID.SIZE];
        return UUID.from_bytes(bytes.*);
    }

    const uuid = UUID.v7(io);
    {
        var file = try cwd.createFile(io, ".node-id", .{});
        defer file.close(io);

        var write_buf: [UUID.SIZE]u8 = undefined;
        var writer = file.writer(io, &write_buf);
        try writer.interface.writeAll(&uuid.as_bytes());
        try writer.interface.flush();
    }
    return uuid;
}

test "ref all" {
    std.testing.refAllDecls(@import("UUID.zig"));
    std.testing.refAllDecls(@import("path.zig"));
    std.testing.refAllDecls(@import("storage/MemoryStorage.zig"));
}
