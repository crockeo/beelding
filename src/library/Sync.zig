const Sync = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const Storage = @import("interfaces/Storage.zig");
const Transport = @import("interfaces/Transport.zig");
const TrustStore = @import("TrustStore.zig");
const UUID = @import("UUID.zig");
const with_timeout = @import("timeout.zig").with_timeout;

const FRAME_DELIMITER = 0;
const MAX_HANDSHAKE_FRAME_SIZE = 4096;
const POSITION_KEY_PREFIX = "beelding/sync/position/";
const SIGNATURE_WIDTH = 2 * Ed25519.Signature.encoded_length;
const STORAGE_ID_KEY = "beelding/sync/storage_id";

// TODO: redo this around the new TrustStore model

pub const Options = struct {
    batch_blocks: usize = 100,
    batch_bytes: usize = 1024 * 1024,
    handshake_timeout: Io.Duration = .fromSeconds(5),
    idle_timeout: Io.Duration = .fromSeconds(30),
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    trust_store: *TrustStore,
    storage: *Storage,
};

pub const Role = enum(u8) {
    dialer,
    accepter,

    fn other(self: Role) Role {
        return switch (self) {
            .dialer => .accepter,
            .accepter => .dialer,
        };
    }
};

const Hello = struct {
    public_key: Ed25519.PublicKey,
    storage_id: UUID,
    challenge: [32]u8,
};

const Peer = struct {
    public_key: Ed25519.PublicKey,
    storage_id: UUID,
};

const Position = struct {
    sequence: u64,
};

const Batch = struct {
    blocks: []const Storage.Block,
    sequence: u64,
    last: bool,
};

options: Options = .{},

pub fn run(
    self: *const Sync,
    io: Io,
    context: Context,
    connection: *Transport.Connection,
    role: Role,
    expected_peer: ?Ed25519.PublicKey,
) !void {
    var handshake = try with_timeout(Handshake, io, self.options.handshake_timeout, Handshake.perform, .{
        io,
        context,
        connection,
        role,
        expected_peer,
    });

    const Outcome = union(enum) {
        sent: anyerror!void,
        received: anyerror!void,
    };
    var outcomes: [2]Outcome = undefined;
    var halves = Io.Select(Outcome).init(io, &outcomes);
    defer halves.cancelDiscard();

    const session = &handshake.session;
    try halves.concurrent(.sent, send_batches, .{ self, io, context, session, handshake.position });
    try halves.concurrent(.received, receive_batches, .{ self, io, context, session });
    for (0..outcomes.len) |_| {
        switch (try halves.await()) {
            inline else => |result| try result,
        }
    }
}

fn send_batches(
    self: *const Sync,
    io: Io,
    context: Context,
    session: *Session,
    position: Position,
) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(context.allocator);
    defer arena.deinit();

    var sequence = position.sequence;
    while (true) {
        _ = arena.reset(.retain_capacity);
        const batch = try self.load_batch(arena.allocator(), io, context, sequence);
        const frame = try session.encode(arena.allocator(), io, batch);
        try with_timeout(void, io, self.options.idle_timeout, write_frame, .{ session.connection, frame });
        if (batch.last) {
            return;
        }
        sequence = batch.sequence;
    }
}

fn load_batch(
    self: *const Sync,
    arena: std.mem.Allocator,
    io: Io,
    context: Context,
    after: u64,
) !Batch {
    const transaction = try context.storage.begin(io, .read);
    defer transaction.deinit(io);

    const entries = try transaction.query(arena, io, .{
        .from = &Storage.sequence_key(after +| 1),
        .limit = self.options.batch_blocks,
    });

    var blocks = std.ArrayList(Storage.Block).empty;
    var sequence = after;
    var size: usize = 0;
    for (entries) |entry| {
        size += entry.block.kind.len;
        size += if (entry.block.contents) |contents| contents.len else 0;
        if (blocks.items.len > 0 and size > self.options.batch_bytes) {
            break;
        }
        try blocks.append(arena, entry.block);
        sequence = entry.sequence;
    }
    return .{
        .blocks = blocks.items,
        .sequence = sequence,
        .last = blocks.items.len < self.options.batch_blocks and blocks.items.len == entries.len,
    };
}

fn receive_batches(self: *const Sync, io: Io, context: Context, session: *Session) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(context.allocator);
    defer arena.deinit();

    while (true) {
        _ = arena.reset(.retain_capacity);
        const frame = try with_timeout([]const u8, io, self.options.idle_timeout, read_frame, .{
            arena.allocator(),
            session.connection,
            Io.Limit.unlimited,
        });
        const batch = try session.decode_leaky(Batch, arena.allocator(), frame);
        try save_batch(arena.allocator(), io, context, session.peer, batch);
        if (batch.last) {
            return;
        }
    }
}

fn save_batch(
    arena: std.mem.Allocator,
    io: Io,
    context: Context,
    peer: Peer,
    batch: Batch,
) !void {
    const transaction = try context.storage.begin(io, .write);
    defer transaction.deinit(io);

    for (batch.blocks) |block| {
        const existing = try transaction.get(arena, io, &.{block.id});
        if (existing.len > 0 and !block.supersedes(&existing[0].block)) {
            continue;
        }
        try transaction.set(io, &.{block});
    }

    const position = try load_position(arena, io, transaction, peer);
    if (batch.sequence > position.sequence) {
        try save_position(arena, io, transaction, peer, .{ .sequence = batch.sequence });
    }

    try transaction.commit(io);
}

fn load_position(
    arena: std.mem.Allocator,
    io: Io,
    transaction: *Storage.Transaction,
    peer: Peer,
) !Position {
    const key = position_key(peer);
    const value = try transaction.get_local(arena, io, &key) orelse {
        return .{ .sequence = 0 };
    };
    return try std.json.parseFromSliceLeaky(Position, arena, value, .{});
}

fn save_position(
    arena: std.mem.Allocator,
    io: Io,
    transaction: *Storage.Transaction,
    peer: Peer,
    position: Position,
) !void {
    const key = position_key(peer);
    try transaction.set_local(io, &key, try std.json.Stringify.valueAlloc(arena, position, .{}));
}

fn position_key(peer: Peer) [POSITION_KEY_PREFIX.len + 2 * Ed25519.PublicKey.encoded_length + 1 + 36]u8 {
    const public_key = std.fmt.bytesToHex(peer.public_key.toBytes(), .lower);
    return POSITION_KEY_PREFIX.* ++ public_key ++ "/".* ++ peer.storage_id.as_string();
}

fn load_storage_id(io: Io, context: Context) !UUID {
    var arena = std.heap.ArenaAllocator.init(context.allocator);
    defer arena.deinit();

    const transaction = try context.storage.begin(io, .write);
    defer transaction.deinit(io);

    if (try transaction.get_local(arena.allocator(), io, STORAGE_ID_KEY)) |value| {
        return try UUID.from_string(value);
    }
    const storage_id = UUID.v7(io);
    try transaction.set_local(io, STORAGE_ID_KEY, &storage_id.as_string());
    try transaction.commit(io);
    return storage_id;
}

const Handshake = struct {
    session: Session,
    position: Position,

    fn perform(
        io: Io,
        context: Context,
        connection: *Transport.Connection,
        role: Role,
        expected_peer: ?Ed25519.PublicKey,
    ) anyerror!Handshake {
        var arena_state = std.heap.ArenaAllocator.init(context.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const our_hello = try create_hello(arena, io, context);
        try write_frame(connection, our_hello);

        const their_hello = try read_frame(arena, connection, .limited(MAX_HANDSHAKE_FRAME_SIZE));
        const hello = try std.json.parseFromSliceLeaky(Hello, arena, their_hello, .{ .ignore_unknown_fields = true });
        try check_peer(io, context.trust_store, hello.public_key, expected_peer);

        _ = role;
        // TODO: TrustStore doesn't actually include the current device's public key.
        @panic("TODO");
        // var session = Session{
        //     .connection = connection,
        //     .hellos = switch (role) {
        //         .dialer => hash_hellos(our_hello, their_hello),
        //         .accepter => hash_hellos(their_hello, our_hello),
        //     },
        //     .key_pair = context.trust_store.key_pair,
        //     .peer = .{ .public_key = hello.public_key, .storage_id = hello.storage_id },
        //     .role = role,
        // };

        // const our_position = blk: {
        //     const transaction = try context.storage.begin(io, .read);
        //     defer transaction.deinit(io);
        //     break :blk try load_position(arena, io, transaction, session.peer);
        // };
        // try write_frame(connection, try session.encode(arena, io, our_position));

        // const their_position = try read_frame(arena, connection, .limited(MAX_HANDSHAKE_FRAME_SIZE));
        // return .{
        //     .position = try session.decode_leaky(Position, arena, their_position),
        //     .session = session,
        // };
    }

    fn create_hello(arena: std.mem.Allocator, io: Io, context: Context) ![]const u8 {
        _ = arena;
        _ = io;
        _ = context;
        @panic("TODO");
        // var hello = Hello{
        //     .public_key = context.trust_store.key_pair.public_key,
        //     .storage_id = try load_storage_id(io, context),
        //     .challenge = undefined,
        // };
        // try io.randomSecure(&hello.challenge);
        // return try std.json.Stringify.valueAlloc(arena, hello, .{});
    }

    fn check_peer(
        io: Io,
        profile: *TrustStore,
        public_key: Ed25519.PublicKey,
        expected_peer: ?Ed25519.PublicKey,
    ) !void {
        if (expected_peer) |expected| {
            if (!std.mem.eql(u8, &public_key.toBytes(), &expected.toBytes())) {
                return error.UnexpectedPeer;
            }
        }
        if (!try profile.trustsDevice(io, public_key)) {
            return error.UntrustedPeer;
        }
    }

    fn hash_hellos(dialer: []const u8, accepter: []const u8) [Session.Hash.digest_length]u8 {
        var hash = Session.Hash.init(.{});
        hash.update(dialer);
        hash.update(&.{FRAME_DELIMITER});
        hash.update(accepter);
        return hash.finalResult();
    }
};

const Session = struct {
    connection: *Transport.Connection,
    hellos: [Hash.digest_length]u8,
    key_pair: Ed25519.KeyPair,
    peer: Peer,
    received: u64 = 0,
    role: Role,
    sent: u64 = 0,

    const Hash = std.crypto.hash.sha2.Sha256;

    fn encode(self: *Session, arena: std.mem.Allocator, io: Io, message: anytype) ![]const u8 {
        var writer = Io.Writer.Allocating.init(arena);
        try writer.writer.splatByteAll(0, SIGNATURE_WIDTH);
        try std.json.Stringify.value(message, .{}, &writer.writer);

        const frame = writer.written();
        var signer = try self.key_pair.signer(null, io);
        self.update(&signer, self.role, self.sent, frame[SIGNATURE_WIDTH..]);
        frame[0..SIGNATURE_WIDTH].* = std.fmt.bytesToHex(signer.finalize().toBytes(), .lower);
        self.sent += 1;
        return frame;
    }

    fn decode_leaky(self: *Session, comptime T: type, arena: std.mem.Allocator, frame: []const u8) !T {
        if (frame.len < SIGNATURE_WIDTH) {
            return error.InvalidFrame;
        }
        const payload = frame[SIGNATURE_WIDTH..];

        var signature: [Ed25519.Signature.encoded_length]u8 = undefined;
        _ = try std.fmt.hexToBytes(&signature, frame[0..SIGNATURE_WIDTH]);
        var verifier = try Ed25519.Signature.fromBytes(signature).verifier(self.peer.public_key);
        self.update(&verifier, self.role.other(), self.received, payload);
        try verifier.verify();
        self.received += 1;

        return try std.json.parseFromSliceLeaky(T, arena, payload, .{ .ignore_unknown_fields = true });
    }

    fn update(self: *const Session, state: anytype, sender: Role, index: u64, payload: []const u8) void {
        state.update("beelding/sync/2");
        state.update(&self.hellos);
        state.update(&.{@backingInt(sender)});
        state.update(&std.mem.toBytes(std.mem.nativeToBig(u64, index)));
        state.update(payload);
    }
};

fn write_frame(connection: *Transport.Connection, frame: []const u8) anyerror!void {
    try connection.writer.writeAll(frame);
    try connection.writer.writeByte(FRAME_DELIMITER);
    try connection.writer.flush();
}

fn read_frame(
    arena: std.mem.Allocator,
    connection: *Transport.Connection,
    limit: Io.Limit,
) anyerror![]const u8 {
    var frame = Io.Writer.Allocating.init(arena);
    _ = try connection.reader.streamDelimiterLimit(&frame.writer, FRAME_DELIMITER, limit);
    _ = try connection.reader.takeByte();
    return frame.written();
}
