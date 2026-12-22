const TailscaleBroadcaster = @This();

const std = @import("std");
const Io = std.Io;

const Config = @import("../Config.zig");
const Discovery = @import("../Discovery.zig");
const Profile = @import("../Profile.zig");

allocator: std.mem.Allocator,
config: Config,
discovery_loop_fut: Io.Future(void),
interface: Discovery.Broadcaster,
io: Io,
mutex: Io.Mutex,
profile: Profile,
socket: Io.net.Socket,
tailscale_peers: []const Io.net.IpAddress,

pub fn init(
    allocator: std.mem.Allocator,
    io: Io,
    config: Config,
    profile: Profile,
    socket: Io.net.Socket,
) Discovery.Error!*TailscaleBroadcaster {
    const self = try allocator.create(TailscaleBroadcaster);
    errdefer allocator.destroy(self);

    self.* = .{
        .allocator = allocator,
        .config = config,
        .discovery_loop_fut = undefined,
        .interface = .{ .vtable = &.{ .broadcast = broadcast } },
        .io = io,
        .mutex = .init,
        .profile = profile,
        .socket = socket,
        .tailscale_peers = &.{},
    };

    self.discovery_loop_fut = try io.concurrent(discovery_loop, .{self});
    errdefer self.discovery_loop_fut.cancel(io);

    return self;
}

pub fn deinit(self: *TailscaleBroadcaster) void {
    self.discovery_loop_fut.cancel(self.io);
    if (self.tailscale_peers.len > 0) {
        self.allocator.free(self.tailscale_peers);
    }
    self.allocator.destroy(self);
}

fn broadcast(interface: *Discovery.Broadcaster, io: Io) Discovery.Error!void {
    const self: *TailscaleBroadcaster = @fieldParentPtr("interface", interface);
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    const packet = Discovery.Packet{
        .public_key = self.profile.key_pair.public_key,
        .sync_port = self.config.ip_port_config.sync_port_ingress,
    };
    for (self.tailscale_peers) |peer| {
        // TODO: maybe capture errors and report the first/last one
        // instead of bailing after the first failure
        try self.socket.send(io, &peer, &packet.to_buf());
    }
}

fn discovery_loop(self: *TailscaleBroadcaster) void {
    while (true) {
        self.discovery_impl() catch |err| {
            std.log.err("Failed to discover tailscale peers: {}", .{err});
        };
        self.io.sleep(.fromSeconds(5), .cpu_thread) catch break;
    }
}

fn discovery_impl(self: *TailscaleBroadcaster) !void {
    // TODO: prefer to do this through the UDS if it exists.
    //
    // Linux = /var/run/tailscale/tailscaled.socket
    // Darwin = /var/run/tailscaled.socket
    var proc = try std.process.spawn(self.io, .{
        .argv = &.{ "tailscale", "status", "--json" },
        .stdout = .pipe,
    });
    var stdout = proc.stdout.?;

    var arena = std.heap.ArenaAllocator.init(self.allocator);
    const arena_allocator = arena.allocator();
    defer arena.deinit();

    var read_buf: [1024]u8 = undefined;
    var reader = stdout.reader(self.io, &read_buf);
    var json_reader = std.json.Reader{
        .reader = &reader.interface,
        .scanner = .initStreaming(arena_allocator),
    };

    const status = try std.json.parseFromTokenSourceLeaky(
        struct {
            Peer: std.json.ArrayHashMap(struct {
                TailscaleIPs: []const []const u8,
            }),
        },
        arena_allocator,
        &json_reader,
        .{ .ignore_unknown_fields = true },
    );
    _ = try proc.wait(self.io);

    var new_tailscale_peers = std.ArrayList(Io.net.IpAddress).empty;
    errdefer new_tailscale_peers.deinit(self.allocator);

    for (status.Peer.map.values()) |peer| {
        for (peer.TailscaleIPs) |peer_ip_str| {
            const peer_ip = Io.net.IpAddress.parse(
                peer_ip_str,
                self.config.ip_port_config.discovery_port_egress,
            ) catch continue;
            try new_tailscale_peers.append(self.allocator, peer_ip);
            break;
        }
    }

    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);

    if (self.tailscale_peers.len > 0) {
        self.allocator.free(self.tailscale_peers);
    }

    if (new_tailscale_peers.items.len == 0) {
        new_tailscale_peers.deinit(self.allocator);
        self.tailscale_peers = &.{};
    } else {
        self.tailscale_peers = try new_tailscale_peers.toOwnedSlice(self.allocator);
    }
}
