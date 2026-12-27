const std = @import("std");
const Io = std.Io;

const beelding = @import("beelding");

const ShutdownSignal = @import("ShutdownSignal.zig");

pub const std_options_debug_io = @import("debug_io.zig").debug_io;

const Config = struct {
    database_path: []const u8,
    private_key_path: []const u8,
    trusted_public_keys: []const []const u8,
    tcp_address: []const u8,
    udp: struct {
        address: []const u8,
        targets: []const []const u8,
    },
    uds_path: []const u8,

    fn load(arena: std.mem.Allocator, io: Io, file: *Io.File) !Config {
        var read_buf: [8192]u8 = undefined;
        var reader = file.reader(io, &read_buf);
        var json_reader = std.json.Reader.init(arena, &reader.interface);
        return try std.json.parseFromTokenSourceLeaky(Config, arena, &json_reader, .{});
    }
};

pub fn main(init: std.process.Init) !void {
    const shutdown_signal = ShutdownSignal.init();

    const arena = init.arena.allocator();
    const config = blk: {
        const config_path = init.environ_map.get("BEELDING_CONFIG_PATH") orelse "beelding-daemon.json";
        var file = try Io.Dir.cwd().openFile(init.io, config_path, .{});
        defer file.close(init.io);
        break :blk try Config.load(arena, init.io, &file);
    };

    const trusted_public_keys = blk: {
        const trusted_public_keys = try arena.alloc(std.crypto.sign.Ed25519.PublicKey, config.trusted_public_keys.len);
        for (0.., config.trusted_public_keys) |i, trusted_public_key| {
            trusted_public_keys[i] = try parsePublicKey(trusted_public_key);
        }
        break :blk trusted_public_keys;
    };

    // Discovery
    const udp_targets = blk: {
        const udp_targets = try init.arena.allocator().alloc(Io.net.IpAddress, config.udp.targets.len);
        for (0.., config.udp.targets) |i, target| {
            udp_targets[i] = try parseAddress(target);
        }
        break :blk udp_targets;
    };
    var udp_discovery = try beelding.components.discovery.UdpDiscovery.init(
        init.gpa,
        init.io,
        try parseAddress(config.udp.address),
        udp_targets,
    );
    defer udp_discovery.deinit(init.io);

    // Storage
    var sqlite_storage = try beelding.components.storage.SqliteStorage.init(
        init.gpa,
        config.database_path,
        &.{},
    );
    defer sqlite_storage.deinit();

    // Transport
    var tcp_transport = try beelding.components.transport.TcpTransport.init(
        init.io,
        try parseAddress(config.tcp_address),
    );
    defer tcp_transport.deinit(init.io);

    var uds_transport = try beelding.components.transport.UnixTransport.init_server(
        init.io,
        config.uds_path,
    );
    defer uds_transport.deinit(init.io);

    // ...putting it all together
    const profile = try beelding.Profile.load(init.io, config.private_key_path, trusted_public_keys);
    const node = try beelding.Node.init(init.gpa, init.io, .{
        .discoveries = &.{&udp_discovery.interface},
        .profile = profile,
        .storage = &sqlite_storage.interface,
        .transports = &.{ &tcp_transport.interface, &uds_transport.interface },
    });
    defer node.deinit();

    try shutdown_signal.wait();
}

fn parseAddress(str: []const u8) !Io.net.IpAddress {
    const host, const port_str = std.mem.cutScalarLast(u8, str, ':') orelse return error.InvalidIpAddress;
    const port = std.fmt.parseInt(u16, port_str, 10) catch return error.InvalidIpAddress;
    if (std.mem.startsWith(u8, host, "[") and std.mem.endsWith(u8, host, "]")) {
        return .{ .ip6 = try .parse(host[1 .. host.len - 1], port) };
    }
    return .{ .ip4 = try .parse(host, port) };
}

fn parsePublicKey(openssh_public_key: []const u8) !std.crypto.sign.Ed25519.PublicKey {
    // NOTE: there may be more pieces to the SSH key,
    // but anything after these first two pieces are not load-bearing,
    // and can be safely ignored.
    var iter = std.mem.splitScalar(u8, openssh_public_key, ' ');
    const algorithm = iter.next() orelse return error.InvalidPublicKey;
    const payload_b64 = iter.next() orelse return error.InvalidPublicKey;

    if (!std.mem.eql(u8, algorithm, "ssh-ed25519")) return error.InvalidPublicKey;

    if (payload_b64.len != 68) return error.InvalidPublicKey;
    var payload: [51]u8 = undefined;
    try std.base64.standard_no_pad.Decoder.decode(&payload, payload_b64);

    var reader = Io.Reader.fixed(&payload);

    const first_header = std.mem.readInt(u32, try reader.takeArray(4), .big);
    if (first_header != 11) return error.InvalidPublicKey;

    const payload_algorithm = try reader.takeArray("ssh-ed25519".len);
    if (!std.mem.eql(u8, payload_algorithm, "ssh-ed25519")) return error.InvalidPublicKey;

    const second_header = std.mem.readInt(u32, try reader.takeArray(4), .big);
    if (second_header != 32) return error.InvalidPublicKey;

    return try .fromBytes((try reader.takeArray(32)).*);
}
