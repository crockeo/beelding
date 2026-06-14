const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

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
    _ = storage;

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

    const peer_public_key = blk: {
        for (config.trusted_public_keys) |trusted_public_key| {
            Ed25519.Signature.fromBytes(our_signed_challenge).verify(
                &our_unsigned_challenge,
                trusted_public_key,
            ) catch continue;
            break :blk trusted_public_key;
        }
        return error.UntrustedPeer;
    };

    _ = peer_public_key;

    // TODO: do the rest of the sync algorithm
    //
    // - send the last time we've synced with the peer
    //
    // - receive the last time the peer has synced with us
    //
    // - split into 2 threads:
    //   - reader thread -> read Blocks over the wire and save to Storage
    //   - writer thread -> write Blocks since last modification time to Storage
    //
    //
    // But to do this we need to build some more capabilities:
    //
    // - track per-peer synchronization times
    //
    // - stamp each Block with the last time *this node* has modified a Block
    //   - a Block needs a universal `modified_at` to say "this is when this Block last changed"
    //   - but it also needs a per-node `node_modified_this_block` or whatever,
    //     to say "this is when this Block was last changed *on this node*"
    //
    // - to do this, we need to have a canonical concept of "timestamp,"
    //   can just do something like UTC milliseconds timestamp,
    //   or get fancy and do a proper DateTime
    //
    // - and then we need to have an interface of `Storage`
    //   that will let one iterate through transactions
    //   which are newer than a given point in time
}
