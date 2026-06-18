const std = @import("std");
const Clock = std.Io.Clock;
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const Config = @import("Config.zig");
const Profile = @import("Profile.zig");
const Storage = @import("Storage.zig");

const CHALLENGE_WIDTH = 64;
const NOISE_WIDTH = 32;

/// Sync performs a single synchronization call between this node
/// and a peer which is on the other end of the reader/writer stream.
///
/// High level sync algorithm looks like:
///
/// - Bidirectional Ed25519 challenge + response.
/// - Each node presents the other with the last known modified time of the peer.
/// - Fork into two threads:
///   - Reader thread -- accepts Storage.Blocks and merges them into the store.
///   - Writer thread -- sends Storage.Blocks newer than the peer's modified at.
pub fn sync(
    allocator: std.mem.Allocator,
    io: Io,
    config: Config,
    profile: Profile,
    storage: *Storage,
    reader: *Io.Reader,
    writer: *Io.Writer,
) !void {
    const start_of_sync = Clock.real.now(io);

    const peer_public_key = try validate_trusted_peer(io, config, profile, writer, reader);
    const last_seen_ts = try exchange_last_sync_timestamps(
        io,
        storage,
        writer,
        reader,
        peer_public_key,
    );

    var consume_fut = try io.concurrent(consume_thread, .{
        allocator,
        io,
        storage,
        reader,
    });
    var publish_fut = try io.concurrent(publish_thread, .{
        allocator,
        io,
        storage,
        writer,
        last_seen_ts,
    });

    try consume_fut.await(io);
    try publish_fut.await(io);

    // We defer this to the end of the sync because if we encounter an error
    // we want to retry a sync from the last sync time
    // so that we don't skip any records by accident.
    try storage.set_peer_sync_timestamp(io, peer_public_key, start_of_sync);
}

fn validate_trusted_peer(
    io: Io,
    config: Config,
    profile: Profile,
    writer: *Io.Writer,
    reader: *Io.Reader,
) !Ed25519.PublicKey {
    var our_unsigned_challenge: [CHALLENGE_WIDTH]u8 = undefined;
    try Io.randomSecure(io, &our_unsigned_challenge);
    try writer.writeAll(&our_unsigned_challenge);
    try writer.flush();

    {
        var their_unsigned_challenge: [CHALLENGE_WIDTH]u8 = undefined;
        try reader.readSliceAll(&their_unsigned_challenge);

        var noise: [NOISE_WIDTH]u8 = undefined;
        try Io.randomSecure(io, &noise);
        const their_signed_challenge = try profile.key_pair.sign(&their_unsigned_challenge, noise);

        try writer.writeAll(&their_signed_challenge.toBytes());
        try writer.flush();
    }

    var our_signed_challenge: [CHALLENGE_WIDTH]u8 = undefined;
    try reader.readSliceAll(&our_signed_challenge);

    return blk: {
        for (config.trusted_public_keys) |trusted_public_key| {
            Ed25519.Signature.fromBytes(our_signed_challenge).verify(
                &our_unsigned_challenge,
                trusted_public_key,
            ) catch continue;
            break :blk trusted_public_key;
        }
        return error.UntrustedPeer;
    };
}

fn exchange_last_sync_timestamps(
    io: Io,
    storage: *Storage,
    writer: *Io.Writer,
    reader: *Io.Reader,
    peer_public_key: Ed25519.PublicKey,
) !Timestamp {
    var buf: [12]u8 = undefined;
    {
        const peer_sync_timestamp_ns = if (try storage.get_peer_sync_timestamp(
            io,
            peer_public_key,
        )) |sync_timestamp|
            sync_timestamp.nanoseconds
        else
            0;
        std.mem.writeInt(i96, &buf, peer_sync_timestamp_ns, .little);
        try writer.writeAll(&buf);
        try writer.flush();
    }

    try reader.readSliceAll(&buf);
    const our_sync_timestamp_ns = std.mem.readInt(i96, &buf, .little);
    return Timestamp{ .nanoseconds = our_sync_timestamp_ns };
}

// TODO: Low key feeling like this is all giga race condition-ey.
// Going to have to go through and do a pass to make sure this isn't busted.

fn consume_thread(
    allocator: std.mem.Allocator,
    io: Io,
    storage: *Storage,
    reader: *Io.Reader,
) !void {
    var tx = try storage.begin(io);
    errdefer tx.rollback(io) catch {};

    while (true) {
        const block = Storage.Block.deserialize(allocator, reader) catch |err| {
            if (err == error.EndOfStream) {
                break;
            }
            return err;
        };
        defer block.deinit(allocator);
        try tx.set(io, block);
    }

    try tx.commit(io);
}

fn publish_thread(
    allocator: std.mem.Allocator,
    io: Io,
    storage: *Storage,
    writer: *Io.Writer,
    last_seen_ts: Timestamp,
) !void {
    var tx = try storage.begin(io);
    defer tx.rollback(io) catch {};

    const blocks = try tx.list_since(allocator, io, last_seen_ts);
    defer {
        for (blocks) |block| {
            block.deinit(allocator);
        }
        allocator.free(blocks);
    }

    for (blocks) |block| {
        try block.serialize(writer);
    }
}
