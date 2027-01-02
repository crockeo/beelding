const Node = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const Announcement = @import("Announcement.zig");
const Discovery = @import("interfaces/Discovery.zig");
const Storage = @import("interfaces/Storage.zig");
const Sync = @import("Sync.zig");
const Transport = @import("interfaces/Transport.zig");
const TrustStore = @import("TrustStore.zig");
const with_timeout = @import("timeout.zig").with_timeout;

pub const Durations = struct {
    announce_interval: Io.Duration = .fromSeconds(5),
    dial_timeout: Io.Duration = .fromSeconds(5),
    peer_expiry: Io.Duration = .fromSeconds(30),
    retry_interval: Io.Duration = .fromSeconds(1),
    sync_interval: Io.Duration = .fromSeconds(1),
};

pub const Options = struct {
    durations: Durations = .{},
    trust_store: *TrustStore,
    storage: *Storage,
    discoveries: []const *Discovery = &.{},
    sync: Sync.Options = .{},
    transports: []const *Transport = &.{},
};

const KnownPeer = struct {
    announcement: Announcement,
    arena: std.heap.ArenaAllocator,
    last_seen: Timestamp,
    source: ?Io.net.IpAddress,
};

const Candidate = struct {
    peer: Transport.Peer,
    transport: *Transport,
};

allocator: std.mem.Allocator,
context: Sync.Context,
discoveries: []const *Discovery,
durations: Durations,
io: Io,
mutex: Io.Mutex,
peers: std.AutoHashMapUnmanaged([Ed25519.PublicKey.encoded_length]u8, KnownPeer),
sync: Sync,
tasks: Io.Group,
transports: []const *Transport,

pub fn init(allocator: std.mem.Allocator, io: Io, options: Options) !*Node {
    const self = try allocator.create(Node);
    errdefer allocator.destroy(self);

    const discoveries = try allocator.dupe(*Discovery, options.discoveries);
    errdefer allocator.free(discoveries);

    const transports = try allocator.dupe(*Transport, options.transports);
    errdefer allocator.free(transports);

    self.* = .{
        .allocator = allocator,
        .context = .{
            .allocator = allocator,
            .trust_store = options.trust_store,
            .storage = options.storage,
        },
        .discoveries = discoveries,
        .durations = options.durations,
        .io = io,
        .mutex = .init,
        .peers = .empty,
        .sync = .{ .options = options.sync },
        .tasks = .init,
        .transports = transports,
    };
    errdefer self.deinit_peers();
    errdefer self.tasks.cancel(io);

    for (transports) |transport| {
        switch (transport.direction) {
            .both, .listen => try self.tasks.concurrent(io, accept_loop, .{ self, transport }),
            .dial => try self.tasks.concurrent(io, dial_loop, .{ self, transport }),
        }
    }
    for (discoveries) |discovery| {
        try self.tasks.concurrent(io, receive_loop, .{ self, discovery });
        try self.tasks.concurrent(io, announce_loop, .{ self, discovery });
    }

    return self;
}

pub fn deinit(self: *Node) void {
    self.tasks.cancel(self.io);
    self.deinit_peers();
    self.allocator.free(self.transports);
    self.allocator.free(self.discoveries);
    self.allocator.destroy(self);
}

fn deinit_peers(self: *Node) void {
    var peers = self.peers.valueIterator();
    while (peers.next()) |peer| {
        peer.arena.deinit();
    }
    self.peers.deinit(self.allocator);
}

fn accept_loop(self: *Node, transport: *Transport) Io.Cancelable!void {
    var connections = Io.Group.init;
    defer connections.cancel(self.io);

    while (true) {
        const connection = transport.accept(self.allocator, self.io) catch |err| {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            std.log.err("Failed to accept connection over {s}: {}", .{ transport.id, err });
            try self.io.sleep(self.durations.retry_interval, .awake);
            continue;
        };
        connections.concurrent(self.io, serve, .{ self, transport, connection }) catch |err| {
            std.log.err("Failed to serve connection over {s}: {}", .{ transport.id, err });
            connection.close(self.io);
        };
    }
}

fn serve(self: *Node, transport: *Transport, connection: *Transport.Connection) Io.Cancelable!void {
    defer connection.close(self.io);
    self.sync.run(self.io, self.context, connection, .accepter, null) catch |err| {
        if (err == error.Canceled) {
            return error.Canceled;
        }
        std.log.err("Failed to serve sync over {s}: {}", .{ transport.id, err });
    };
}

fn dial_loop(self: *Node, transport: *Transport) Io.Cancelable!void {
    var is_failing = false;
    while (true) {
        if (self.dial_and_sync(transport, null)) {
            is_failing = false;
        } else |err| {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            if (!is_failing) {
                std.log.warn("Failed to sync over {s}, will keep trying: {}", .{ transport.id, err });
            }
            is_failing = true;
        }
        try self.io.sleep(self.durations.sync_interval, .awake);
    }
}

fn dial_and_sync(self: *Node, transport: *Transport, peer: ?Transport.Peer) !void {
    var connection: ?*Transport.Connection = null;
    defer if (connection) |c| c.close(self.io);
    try with_timeout(void, self.io, self.durations.dial_timeout, dial, .{ self, transport, peer, &connection });

    const expected_peer = if (peer) |p| p.public_key else null;
    try self.sync.run(self.io, self.context, connection.?, .dialer, expected_peer);
}

fn dial(
    self: *Node,
    transport: *Transport,
    peer: ?Transport.Peer,
    connection: *?*Transport.Connection,
) anyerror!void {
    connection.* = try transport.dial(self.allocator, self.io, peer);
}

fn announce_loop(self: *Node, discovery: *Discovery) Io.Cancelable!void {
    while (true) {
        self.announce(discovery) catch |err| {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            std.log.err("Failed to announce: {}", .{err});
        };
        try self.io.sleep(self.durations.announce_interval, .awake);
    }
}

fn announce(self: *Node, discovery: *Discovery) !void {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    var definitions = std.ArrayList(Transport.Definition).empty;
    for (self.transports) |transport| {
        if (transport.params()) |params| {
            try definitions.append(arena_allocator, .{ .id = transport.id, .params = params });
        }
    }

    _ = discovery;
    @panic("TODO");
    // const key_pair = self.context.trust_store.key_pair;
    // const announcement = Announcement{
    //     .public_key = key_pair.public_key,
    //     .announced_at = .now(self.io, .real),
    //     .transports = definitions.items,
    // };
    // try discovery.announce(self.io, try announcement.encode(arena_allocator, self.io, key_pair));
}

fn receive_loop(self: *Node, discovery: *Discovery) Io.Cancelable!void {
    while (true) {
        self.receive(discovery) catch |err| {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            std.log.err("Failed to receive announcement: {}", .{err});
            try self.io.sleep(self.durations.retry_interval, .awake);
        };
    }
}

fn receive(self: *Node, discovery: *Discovery) !void {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    var keep_arena = false;
    defer if (!keep_arena) arena.deinit();

    const received = try discovery.receive(arena.allocator(), self.io);
    const announcement = Announcement.decode_leaky(arena.allocator(), received.announcement) catch |err| {
        if (err == error.OutOfMemory) {
            return err;
        }
        std.log.warn("Ignoring invalid announcement: {}", .{err});
        return;
    };
    if (!self.is_eligible(announcement)) {
        return;
    }

    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);

    const key = announcement.public_key.toBytes();
    const entry = try self.peers.getOrPut(self.allocator, key);
    if (entry.found_existing) {
        const known_at = entry.value_ptr.announcement.announced_at;
        if (announcement.announced_at.nanoseconds <= known_at.nanoseconds) {
            return;
        }
        entry.value_ptr.arena.deinit();
    } else {
        errdefer _ = self.peers.remove(key);
        try self.tasks.concurrent(self.io, peer_loop, .{ self, key });
        std.log.info("Discovered {x}", .{&key});
    }

    entry.value_ptr.* = .{
        .announcement = announcement,
        .arena = arena,
        .last_seen = .now(self.io, .awake),
        .source = received.source,
    };
    keep_arena = true;
}

fn is_eligible(self: *const Node, announcement: Announcement) bool {
    _ = self;
    _ = announcement;
    @panic("TODO");
    // const trust_store = self.context.trust_store;
    // const key = announcement.public_key.toBytes();
    // if (std.mem.eql(u8, &key, &trust_store.key_pair.public_key.toBytes())) {
    //     return false;
    // }

    // if (!trust_store.trusts(announcement.public_key)) {
    //     return false;
    // }

    // for (self.transports) |transport| {
    //     if (find_definition(transport, announcement) != null) return true;
    // }
    // return false;
}

fn peer_loop(self: *Node, key: [Ed25519.PublicKey.encoded_length]u8) Io.Cancelable!void {
    while (true) {
        const active = self.sync_peer(key) catch |err| blk: {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            std.log.err("Failed to sync with {x}: {}", .{ &key, err });
            break :blk true;
        };
        if (!active) {
            std.log.info("Lost {x}", .{&key});
            return;
        }
        try self.io.sleep(self.durations.sync_interval, .awake);
    }
}

fn sync_peer(self: *Node, key: [Ed25519.PublicKey.encoded_length]u8) !bool {
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();

    const candidates = try self.list_candidates(arena.allocator(), key) orelse return false;
    for (candidates) |candidate| {
        var succeeded = false;
        var attempt = Io.Group.init;
        try attempt.concurrent(self.io, attempt_sync, .{ self, candidate, &succeeded });
        try attempt.await(self.io);
        if (succeeded) break;
    }
    return true;
}

fn list_candidates(
    self: *Node,
    allocator: std.mem.Allocator,
    key: [Ed25519.PublicKey.encoded_length]u8,
) !?[]const Candidate {
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);

    const known = self.peers.getPtr(key).?;
    if (known.last_seen.untilNow(self.io, .awake).nanoseconds > self.durations.peer_expiry.nanoseconds) {
        known.arena.deinit();
        _ = self.peers.remove(key);
        return null;
    }

    var candidates = std.ArrayList(Candidate).empty;
    for (self.transports) |transport| {
        const definition = find_definition(transport, known.announcement) orelse continue;
        try candidates.append(allocator, .{
            .peer = .{
                .public_key = known.announcement.public_key,
                .params = try allocator.dupe(u8, definition.params),
                .source = known.source,
            },
            .transport = transport,
        });
    }
    return candidates.items;
}

fn attempt_sync(self: *Node, candidate: Candidate, succeeded: *bool) void {
    self.dial_and_sync(candidate.transport, candidate.peer) catch |err| {
        std.log.err("Failed to sync with {x} over {s}: {}", .{
            &candidate.peer.public_key.toBytes(),
            candidate.transport.id,
            err,
        });
        return;
    };
    succeeded.* = true;
}

fn find_definition(transport: *const Transport, announcement: Announcement) ?Transport.Definition {
    if (transport.direction != .both) {
        return null;
    }
    for (announcement.transports) |definition| {
        if (std.mem.eql(u8, definition.id, transport.id)) return definition;
    }
    return null;
}
