const Node = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const Announcement = @import("Announcement.zig");
const Discovery = @import("interfaces/Discovery.zig");
const Profile = @import("Profile.zig");
const Storage = @import("interfaces/Storage.zig");
const Sync = @import("interfaces/Sync.zig");

pub const Durations = struct {
    announce_interval: Io.Duration = .fromSeconds(5),
    peer_expiry: Io.Duration = .fromSeconds(30),
    retry_interval: Io.Duration = .fromSeconds(1),
    sync_interval: Io.Duration = .fromSeconds(1),
};

pub const Options = struct {
    durations: Durations = .{},
    profile: Profile,
    storage: *Storage,
    discoveries: []const *Discovery = &.{},
    syncs: []const *Sync = &.{},
};

const KnownPeer = struct {
    announcement: Announcement,
    arena: std.heap.ArenaAllocator,
    last_seen: Timestamp,
    source: ?Io.net.IpAddress,
};

const Candidate = struct {
    peer: Sync.Peer,
    sync: *Sync,
};

allocator: std.mem.Allocator,
context: Sync.Context,
discoveries: []const *Discovery,
durations: Durations,
io: Io,
mutex: Io.Mutex,
peers: std.AutoHashMapUnmanaged([Ed25519.PublicKey.encoded_length]u8, KnownPeer),
syncs: []const *Sync,
tasks: Io.Group,

pub fn init(allocator: std.mem.Allocator, io: Io, options: Options) !*Node {
    const self = try allocator.create(Node);
    errdefer allocator.destroy(self);

    const discoveries = try allocator.dupe(*Discovery, options.discoveries);
    errdefer allocator.free(discoveries);

    const syncs = try allocator.dupe(*Sync, options.syncs);
    errdefer allocator.free(syncs);

    self.* = .{
        .allocator = allocator,
        .context = .{
            .allocator = allocator,
            .profile = options.profile,
            .storage = options.storage,
        },
        .discoveries = discoveries,
        .durations = options.durations,
        .io = io,
        .mutex = .init,
        .peers = .empty,
        .syncs = syncs,
        .tasks = .init,
    };
    errdefer self.deinit_peers();
    errdefer self.tasks.cancel(io);

    for (syncs) |sync| {
        try self.tasks.concurrent(io, listen_loop, .{ self, sync });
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
    self.allocator.free(self.syncs);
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

fn listen_loop(self: *Node, sync: *Sync) Io.Cancelable!void {
    while (true) {
        sync.listen(self.io, self.context) catch |err| {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            std.log.err("Failed to listen for {s}: {}", .{ sync.definition().id, err });
        };
        try self.io.sleep(self.durations.retry_interval, .awake);
    }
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

    const definitions = try arena_allocator.alloc(Sync.Definition, self.syncs.len);
    for (definitions, self.syncs) |*definition, sync| {
        definition.* = sync.definition();
    }

    const key_pair = self.context.profile.key_pair;
    const announcement = Announcement{
        .public_key = key_pair.public_key,
        .announced_at = .now(self.io, .real),
        .syncs = definitions,
    };
    try discovery.announce(self.io, try announcement.encode(arena_allocator, self.io, key_pair));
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
    const profile = self.context.profile;
    const key = announcement.public_key.toBytes();
    if (std.mem.eql(u8, &key, &profile.key_pair.public_key.toBytes())) {
        return false;
    }

    const trusted = for (profile.trusted_public_keys) |trusted_public_key| {
        if (std.mem.eql(u8, &key, &trusted_public_key.toBytes())) break true;
    } else false;
    if (!trusted) {
        return false;
    }

    for (self.syncs) |sync| {
        if (find_definition(sync, announcement) != null) return true;
    }
    return false;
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
    for (self.syncs) |sync| {
        const definition = find_definition(sync, known.announcement) orelse continue;
        try candidates.append(allocator, .{
            .peer = .{
                .public_key = known.announcement.public_key,
                .definition = .{
                    .id = try allocator.dupe(u8, definition.id),
                    .params = try allocator.dupe(u8, definition.params),
                },
                .source = known.source,
            },
            .sync = sync,
        });
    }
    return candidates.items;
}

fn attempt_sync(self: *Node, candidate: Candidate, succeeded: *bool) void {
    candidate.sync.sync(self.io, self.context, candidate.peer) catch |err| {
        std.log.err("Failed to sync with {x} over {s}: {}", .{
            &candidate.peer.public_key.toBytes(),
            candidate.peer.definition.id,
            err,
        });
        return;
    };
    succeeded.* = true;
}

fn find_definition(sync: *Sync, announcement: Announcement) ?Sync.Definition {
    const id = sync.definition().id;
    for (announcement.syncs) |definition| {
        if (std.mem.eql(u8, definition.id, id)) return definition;
    }
    return null;
}
