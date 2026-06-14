const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const Config = @import("Config.zig");
const PeerProvider = @import("discovery/PeerProvider.zig");
const Profile = @import("Profile.zig");
const constants = @import("constants.zig");

const Peer = struct {
    addr: Io.net.IpAddress,
    public_key: Ed25519.PublicKey,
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

    const SIZE = MAGIC_BYTES.len + @sizeOf(Ed25519.PublicKey);

    public_key: Ed25519.PublicKey,

    fn from_buf(buf: []const u8) !DiscoveryPacket {
        if (buf.len != SIZE) {
            return error.InvalidDiscoveryPacket;
        }
        if (!std.mem.eql(u8, buf[0..MAGIC_BYTES.len], &MAGIC_BYTES)) {
            return error.InvalidDiscoveryPacket;
        }
        return .{
            .public_key = Ed25519.PublicKey.fromBytes(
                buf[MAGIC_BYTES.len .. MAGIC_BYTES.len + @sizeOf(Ed25519.PublicKey)].*,
            ) catch return error.InvalidDiscoveryPacket,
        };
    }

    fn to_buf(self: DiscoveryPacket) [SIZE]u8 {
        var buf: [SIZE]u8 = undefined;
        {
            var our_writer = Io.Writer.fixed(&buf);
            our_writer.writeAll(&MAGIC_BYTES) catch unreachable;
            our_writer.writeAll(&self.public_key.toBytes()) catch unreachable;
        }
        return buf;
    }
};

/// Discovery provides the interface to discover peers on the network.
pub const Discovery = struct {
    allocator: std.mem.Allocator,
    config: Config,
    discovery_client_fut: Io.Future(void),
    discovery_server_fut: Io.Future(void),
    io: Io,
    mutex: Io.Mutex,
    peer_list: std.ArrayList(Peer),
    peer_providers: []const *PeerProvider,
    profile: Profile,
    socket: Io.net.Socket,

    pub fn init(
        allocator: std.mem.Allocator,
        io: Io,
        config: Config,
        profile: Profile,
        peer_providers: []const *PeerProvider,
    ) !*Discovery {
        const self = try allocator.create(Discovery);
        errdefer allocator.destroy(self);

        self.* = .{
            .allocator = allocator,
            .config = config,
            .discovery_client_fut = undefined,
            .discovery_server_fut = undefined,
            .io = io,
            .mutex = .init,
            .peer_list = .empty,
            .peer_providers = peer_providers,
            .profile = profile,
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
        const packet_data = (DiscoveryPacket{
            .public_key = self.profile.key_pair.public_key,
        }).to_buf();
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
            if (std.mem.eql(
                u8,
                &packet.public_key.bytes,
                &self.profile.key_pair.public_key.bytes,
            )) {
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

        // TODO: expire peers somehow (haven't reached out in a long time? can't reach them?)
        for (self.peer_list.items) |*peer| {
            if (std.mem.eql(
                u8,
                &peer.public_key.bytes,
                &packet.public_key.bytes,
            )) {
                peer.last_acked = Io.Clock.awake.now(self.io);
                return;
            }
        }

        const sender_sync_addr = blk: {
            var addr = sender;
            addr.setPort(constants.SYNC_PORT);
            break :blk addr;
        };

        try self.peer_list.append(self.allocator, .{
            .addr = sender_sync_addr,
            .public_key = packet.public_key,
            .last_acked = Io.Clock.awake.now(self.io),
        });
    }

    // TODO: publish the IP addresses of peers
    pub fn peers(self: *Discovery, allocator: std.mem.Allocator) ![]const Ed25519.PublicKey {
        var public_keys = try allocator.alloc(Ed25519.PublicKey, self.peer_list.items.len);
        errdefer allocator.free(public_keys);

        {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            for (0.., self.peer_list.items) |i, peer| {
                public_keys[i] = peer.public_key;
            }
        }

        return public_keys;
    }

    pub fn dial(self: *const Discovery, io: Io, public_key: Ed25519.PublicKey) !Io.net.Stream {
        for (self.peer_list.items) |peer| {
            if (std.mem.eql(u8, &public_key.bytes, &peer.public_key.bytes)) {
                return try peer.addr.connect(io, .{
                    .mode = .stream,
                    .protocol = .tcp,
                });
            }
        }
        return error.NoSuchPeer;
    }
};
