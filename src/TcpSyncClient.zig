const TcpSyncClient = @This();

const std = @import("std");
const Io = std.Io;

const Discovery = @import("Discovery.zig");
const Profile = @import("Profile.zig");
const Storage = @import("Storage.zig");
const sync = @import("sync.zig");

allocator: std.mem.Allocator,
dial_loop_fut: Io.Future(void),
discovery: *Discovery,
io: Io,
profile: Profile,
storage: *Storage,

pub fn init(
    allocator: std.mem.Allocator,
    io: Io,
    profile: Profile,
    discovery: *Discovery,
    storage: *Storage,
) !*TcpSyncClient {
    const self = try allocator.create(TcpSyncClient);
    errdefer allocator.destroy(self);
    self.* = .{
        .allocator = allocator,
        .dial_loop_fut = undefined,
        .discovery = discovery,
        .io = io,
        .profile = profile,
        .storage = storage,
    };

    self.dial_loop_fut = try io.concurrent(dial_loop, .{self});
    errdefer self.dial_loop_fut.cancel(io);

    return self;
}

pub fn deinit(self: *TcpSyncClient) void {
    self.allocator.destroy(self);
}

fn dial_loop(self: *TcpSyncClient) void {
    while (true) {
        self.dial() catch |err| {
            if (err == Io.Cancelable.Canceled) {
                break;
            }
            std.log.err("Failed to sync to peers: {}", .{err});
        };
        self.io.sleep(.fromSeconds(1), .awake) catch break;
    }
}

fn dial(self: *TcpSyncClient) !void {
    const peers = try self.discovery.peers(self.allocator);
    defer self.allocator.free(peers);

    std.log.info("Syncing with {d} peer(s)...", .{peers.len});
    for (peers) |peer| {
        std.log.info("Syncing with {x}", .{&peer.public_key.bytes});
        self.dial_peer(peer) catch |err| {
            if (err == Io.Cancelable.Canceled) {
                return err;
            }
            std.log.err("Failed to sync with {x}: {}", .{ &peer.public_key.bytes, err });
        };
    }
}

fn dial_peer(self: *TcpSyncClient, peer: *const Discovery.Peer) !void {
    var stream = try peer.dial(self.allocator, self.io);
    defer stream.close(self.io);
    try sync.sync(
        self.allocator,
        self.io,
        self.profile,
        self.storage,
        stream.reader,
        stream.writer,
    );
}
