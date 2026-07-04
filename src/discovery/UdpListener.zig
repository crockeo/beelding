const UdpListener = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const Discovery = @import("../Discovery.zig");

const IpPeer = struct {
    addr: Io.net.IpAddress,
    interface: Discovery.Peer = .{
        .vtable = &.{
            .dial = dial,
        },
    },
    public_key: Ed25519.PublicKey,

    fn dial(interface: *const Discovery.Peer, io: Io) Discovery.Error!Discovery.Stream {
        const self: *const IpPeer = @fieldParentPtr("interface", interface);
        var stream = self.addr.connect(io, .{ .mode = .stream }) catch @panic("TODO");
        errdefer stream.close(io);

        @panic("TODO");
    }
};

allocator: std.mem.Allocator,
interface: Discovery.Listener,
listen_loop_fut: ?Io.Future(void),
mutex: Io.Mutex,
peers: std.ArrayList(IpPeer),
socket: Io.net.Socket,

pub fn init(allocator: std.mem.Allocator, socket: Io.net.Socket) UdpListener {
    return .{
        .allocator = allocator,
        .interface = .{
            .vtable = &.{
                .listen = listen,
                .shutdown = shutdown,
                .active_peers = active_peers,
            },
        },
        .listen_loop_fut = null,
        .mutex = .init,
        .peers = .empty,
        .socket = socket,
    };
}

fn listen(interface: *Discovery.Listener, io: Io) Discovery.Error!void {
    const self: *UdpListener = @fieldParentPtr("interface", interface);
    const new_fut = try io.concurrent(listen_loop, .{ self, io });
    if (self.listen_loop_fut) |*listen_loop_fut| {
        listen_loop_fut.cancel(io);
    }
    self.listen_loop_fut = new_fut;
}

fn listen_loop(self: *UdpListener, io: Io) void {
    var recv_buf: [Discovery.Packet.SIZE]u8 = undefined;
    while (true) {
        const msg = self.socket.receive(io, &recv_buf) catch |err| {
            if (err == Io.Cancelable.Canceled) {
                break;
            }
            std.log.err("Failed to accept UDP message: {}", .{err});
            continue;
        };
        const packet = Discovery.Packet.from_buf(msg.data) catch {
            std.log.warn("Received invalid chatter packet", .{});
            continue;
        };

        self.mutex.lock(io) catch break;
        defer self.mutex.unlock(io);
        blk: {
            for (self.peers.items) |peer| {
                if (std.mem.eql(u8, &peer.public_key.bytes, &packet.public_key.bytes)) {
                    // TODO: update with the current IP address
                    break :blk;
                }
            }
            self.peers.append(
                self.allocator,
                .{ .public_key = packet.public_key, .addr = msg.from },
            ) catch |err| {
                std.log.err("Failed to record new peer: {}", .{err});
            };
        }
    }
}

fn shutdown(interface: *Discovery.Listener, io: Io) Discovery.Error!void {
    const self: *UdpListener = @fieldParentPtr("interface", interface);
    if (self.listen_loop_fut) |*listen_loop_fut| {
        listen_loop_fut.cancel(io);
    }
}

fn active_peers(
    interface: *Discovery.Listener,
    allocator: std.mem.Allocator,
    io: Io,
) Discovery.Error![]const *Discovery.Peer {
    const self: *UdpListener = @fieldParentPtr("interface", interface);
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    var copy = try std.ArrayList(*Discovery.Peer).initCapacity(
        allocator,
        self.peers.items.len,
    );
    errdefer copy.deinit(allocator);
    for (self.peers.items) |*peer| {
        try copy.append(allocator, &peer.interface);
    }
    return try copy.toOwnedSlice(allocator);
}
