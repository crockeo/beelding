const TailscalePeerProvider = @This();

const std = @import("std");
const Io = std.Io;

const constants = @import("../constants.zig");
const PeerProvider = @import("PeerProvider.zig");

peer_provider: PeerProvider = .{
    .vtable = &.{ .peers = TailscalePeerProvider.peers },
},

allocator: std.mem.Allocator,
io: Io,
mutex: Io.Mutex,
populate_peers_fut: Io.Future(void),
tailscale_peers: []const Io.net.IpAddress,

pub fn init(allocator: std.mem.Allocator, io: Io) error{ ConcurrencyUnavailable, OutOfMemory }!*TailscalePeerProvider {
    var self = try allocator.create(TailscalePeerProvider);
    errdefer allocator.destroy(self);
    self.* = TailscalePeerProvider{
        .allocator = allocator,
        .io = io,
        .mutex = .init,
        .populate_peers_fut = undefined,
        .tailscale_peers = &.{},
    };
    self.populate_peers_fut = try io.concurrent(TailscalePeerProvider.populate_peers, .{self});
    return self;
}

pub fn deinit(self: *TailscalePeerProvider) void {
    self.populate_peers_fut.cancel(self.io);
    if (self.tailscale_peers.len > 0) {
        self.allocator.free(self.tailscale_peers);
    }
}

fn populate_peers(self: *TailscalePeerProvider) void {
    while (true) {
        self.populate_peers_impl() catch |err| {
            if (err == Io.Cancelable.Canceled) {
                break;
            }
            std.log.err("Failed to populate Tailscale peers: {}", .{err});
        };
        self.io.sleep(std.Io.Duration.fromSeconds(10), Io.Clock.awake) catch break;
    }
}

fn populate_peers_impl(self: *TailscalePeerProvider) !void {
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

    // TODO: do this streaming? idk how for now
    const buf = blk: {
        var read_buf: [1024]u8 = undefined;
        var reader = stdout.reader(self.io, &read_buf);

        var allocating = std.Io.Writer.Allocating.init(arena_allocator);
        while (true) {
            _ = reader.streamMode(&allocating.writer, .unlimited, .streaming) catch |err| {
                if (err == error.EndOfStream) {
                    break;
                }
                return err;
            };
        }
        break :blk try allocating.toOwnedSlice();
    };

    const status = try std.json.parseFromSliceLeaky(
        struct {
            Peer: std.json.ArrayHashMap(struct {
                TailscaleIPs: []const []const u8,
            }),
        },
        arena_allocator,
        buf,
        .{ .ignore_unknown_fields = true },
    );
    _ = try proc.wait(self.io);

    var new_tailscale_peers = try self.allocator.alloc(Io.net.IpAddress, status.Peer.map.count());
    errdefer self.allocator.free(new_tailscale_peers);

    var i: usize = 0;
    for (status.Peer.map.values()) |peer| {
        for (peer.TailscaleIPs) |peer_ip_str| {
            const peer_ip = Io.net.IpAddress.parse(peer_ip_str, constants.DISCOVERY_PORT) catch continue;
            new_tailscale_peers[i] = peer_ip;
            i += 1;
            break;
        }
    }

    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);

    if (self.tailscale_peers.len > 0) {
        self.allocator.free(self.tailscale_peers);
    }

    if (new_tailscale_peers.len == 0) {
        self.allocator.free(new_tailscale_peers);
        self.tailscale_peers = &.{};
    } else {
        self.tailscale_peers = new_tailscale_peers;
    }
}

fn peers(p: *PeerProvider, allocator: std.mem.Allocator) PeerProvider.Error![]const Io.net.IpAddress {
    const self: *TailscalePeerProvider = @fieldParentPtr("peer_provider", p);
    self.mutex.lock(self.io) catch return PeerProvider.Error.PeerLookupFailed;
    defer self.mutex.unlock(self.io);
    return allocator.dupe(Io.net.IpAddress, self.tailscale_peers) catch {
        return PeerProvider.Error.PeerLookupFailed;
    };
}
