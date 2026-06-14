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
/// - Bidirectional ed25519 challenge + response.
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

    blk: {
        for (config.trusted_public_keys) |trusted_public_key| {
            Ed25519.Signature.fromBytes(our_signed_challenge).verify(
                &our_unsigned_challenge,
                trusted_public_key,
            ) catch continue;
            break :blk;
        }
        return error.UntrustedPeer;
    }

    var futures = [_]Io.Future(void){
        try io.concurrent(read_thread, .{}),
        try io.concurrent(write_thread, .{}),
    };
    for (&futures) |*future| {
        future.await(io);
    }
}

fn read_thread() void {}

fn write_thread() void {}
