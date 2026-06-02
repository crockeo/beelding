const std = @import("std");
const Io = std.Io;

const constants = @import("constants.zig");
const NodeID = @import("NodeID.zig");
const PeerProvider = @import("discovery/PeerProvider.zig");

const Peer = struct {
    node_id: NodeID,
    last_acked: Io.Timestamp,
};

const DiscoveryPacket = struct {
    // Generated from /dev/urandom
    const MAGIC_BYTES = [_]u8{
        11,  242, 216, 230, 182, 53,  140, 51,
        241, 176, 244, 85,  128, 166, 213, 4,
        86,  70,  8,   214, 228, 49,  253, 231,
        116, 182, 113, 237, 69,  72,  3,   88,
        120, 238, 180, 187, 47,  11,  178, 137,
        207, 201, 88,  232, 126, 126, 142, 62,
        178, 116, 94,  80,  35,  196, 243, 2,
        244, 241, 233, 78,  34,  150, 250, 54,
    };

    const SIZE = NodeID.SIZE + MAGIC_BYTES.len;

    node_id: NodeID,

    fn from_buf(buf: []const u8) !DiscoveryPacket {
        if (buf.len != SIZE) {
            return error.InvalidDiscoveryPacket;
        }
        if (!std.mem.eql(u8, buf[0..MAGIC_BYTES.len], &MAGIC_BYTES)) {
            return error.InvalidDiscoveryPacket;
        }
        return .{
            .node_id = NodeID.from_buf(
                buf[MAGIC_BYTES.len .. MAGIC_BYTES.len + @sizeOf(NodeID)],
            ),
        };
    }

    fn to_buf(self: DiscoveryPacket) [SIZE]u8 {
        var buf: [SIZE]u8 = undefined;
        {
            var our_writer = Io.Writer.fixed(&buf);
            our_writer.writeAll(&MAGIC_BYTES) catch unreachable;
            our_writer.writeAll(&self.node_id.as_buf()) catch unreachable;
        }
        return buf;
    }
};

/// Discovery provides the interface to discover peers on the network.
pub const Discovery = struct {
    allocator: std.mem.Allocator,
    discovery_client_fut: Io.Future(void),
    discovery_server_fut: Io.Future(void),
    io: Io,
    mutex: Io.Mutex,
    node_id: NodeID,
    peer_list: std.ArrayList(Peer),
    peer_providers: []const *PeerProvider,
    socket: Io.net.Socket,

    pub fn init(
        allocator: std.mem.Allocator,
        io: Io,
        node_id: NodeID,
        peer_providers: []const *PeerProvider,
    ) !*Discovery {
        const self = try allocator.create(Discovery);
        errdefer allocator.destroy(self);

        self.* = .{
            .allocator = allocator,
            .discovery_client_fut = undefined,
            .discovery_server_fut = undefined,
            .io = io,
            .mutex = .init,
            .node_id = node_id,
            .peer_list = .empty,
            .peer_providers = peer_providers,
            .socket = undefined,
        };

        self.socket = blk: {
            const addr = Io.net.IpAddress{ .ip4 = .{
                .bytes = .{ 0, 0, 0, 0 },
                .port = constants.DISCOVERY_PORT,
            } };
            break :blk try addr.bind(io, .{
                .allow_broadcast = true,
                .mode = .dgram,
                .protocol = .udp,
            });
        };
        errdefer self.socket.close(io);

        self.discovery_client_fut = try io.concurrent(Discovery.discovery_client, .{self});
        errdefer self.discovery_client_fut.cancel(io);

        self.discovery_server_fut = try io.concurrent(Discovery.discovery_server, .{self});
        errdefer self.discovery_server_fut.cancel(io);

        return self;
    }

    pub fn deinit(self: *Discovery) void {
        self.discovery_client_fut.cancel(self.io);
        self.discovery_server_fut.cancel(self.io);
        self.socket.close(self.io);
        self.peer_list.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn discovery_client(self: *Discovery) void {
        const packet_data = (DiscoveryPacket{ .node_id = self.node_id }).to_buf();
        while (true) {
            for (self.peer_providers) |peer_provider| {
                const peer_list = peer_provider.peers(self.allocator) catch continue;
                defer self.allocator.free(peer_list);
                for (peer_list) |peer| {
                    self.send_chatter(peer, &packet_data) catch break;
                }
            }
            Io.sleep(self.io, Io.Duration.fromSeconds(2), Io.Clock.awake) catch {
                break;
            };
        }
    }

    fn send_chatter(
        self: *Discovery,
        addr: Io.net.IpAddress,
        packet_data: []const u8,
    ) Io.Cancelable!void {
        self.socket.send(self.io, &addr, packet_data) catch |err| {
            if (err == Io.Cancelable.Canceled) {
                return Io.Cancelable.Canceled;
            }
            std.log.info("Failed to chatter with peer: {}", .{err});
        };
    }

    fn discovery_server(self: *Discovery) void {
        var recv_buf: [DiscoveryPacket.SIZE]u8 = undefined;
        while (true) {
            const msg = self.socket.receive(self.io, &recv_buf) catch |err| {
                if (err == Io.Cancelable.Canceled) {
                    break;
                }
                std.log.err("Failed to read datagram: {}", .{err});
                continue;
            };
            const packet = DiscoveryPacket.from_buf(msg.data) catch |err| {
                std.log.err("Failed to parse DiscoveryPacket: {}", .{err});
                continue;
            };
            if (packet.node_id.eql(self.node_id)) {
                continue;
            }

            self.recv_chatter(msg.from, packet) catch |err| {
                if (err == Io.Cancelable.Canceled) {
                    break;
                }
                std.log.err("Failed to receive chatter: {}", .{err});
            };
        }
    }

    fn recv_chatter(
        self: *Discovery,
        sender: Io.net.IpAddress,
        packet: DiscoveryPacket,
    ) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);

        // TODO: store IP address
        _ = sender;

        // TODO: expire peers somehow (haven't reached out in a long time? can't reach them?)
        for (self.peer_list.items) |*peer| {
            if (peer.node_id.eql(packet.node_id)) {
                peer.last_acked = Io.Clock.awake.now(self.io);
                return;
            }
        }
        try self.peer_list.append(self.allocator, .{
            .node_id = packet.node_id,
            .last_acked = Io.Clock.awake.now(self.io),
        });
    }

    // TODO: publish the IP addresses of peers
    pub fn peers(self: *Discovery, allocator: std.mem.Allocator) ![]const NodeID {
        var node_ids = try allocator.alloc(NodeID, self.peer_list.items.len);
        errdefer allocator.free(node_ids);

        {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            for (0.., self.peer_list.items) |i, peer| {
                node_ids[i] = peer.node_id;
            }
        }

        return node_ids;
    }
};
