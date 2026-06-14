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
    _ = allocator;

    const peer_public_key = try validate_trusted_peer(io, config, profile, writer, reader);

    const start_of_sync = Clock.real.now(io);
    const last_seen_ts = try exchange_last_sync_timestamps(
        io,
        storage,
        writer,
        reader,
        peer_public_key,
    );

    _ = last_seen_ts;

    // TODO: do the rest of the sync algorithm
    //
    // - split into 2 threads:
    //   - reader thread -> read Blocks over the wire and save to Storage
    //   - writer thread -> write Blocks since last modification time to Storage
    //
    // But to do this we need to build some more capabilities:
    //
    // - and then we need to have an interface of `Storage`
    //   that will let one iterate through blocks
    //   which are newer than a given point in time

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
