const std = @import("std");
const Io = std.Io;
const MlKem768X25519 = std.crypto.kem.hybrid.MlKem768X25519;
const Sha3_256 = std.crypto.hash.sha3.Sha3_256;

const keys = @import("keys.zig");
const TrustStore = @import("TrustStore.zig");

pub const Side = enum {
    initiator,
    responder,

    fn opposite(self: Side) Side {
        return switch (self) {
            .initiator => .responder,
            .responder => .initiator,
        };
    }
};

pub fn sync(
    allocator: std.mem.Allocator,
    io: Io,
    side: Side,
    trust_store: *TrustStore,
    reader: *Io.Reader,
    writer: *Io.Writer,
) !void {
    var secret_exchange = try SecretExchange.run(io, side, reader, writer);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&secret_exchange));

    const handshake = try Handshake.run(allocator, io, trust_store, reader, writer);

    // var key_pair = try MlKem768X25519.KeyPair.generate(io);
    // defer std.crypto.secureZero(u8, std.mem.asBytes(&key_pair));

    // // key_pair.public_key.encaps(io: Io)
    // key_pair.secret_key.decaps(ct: *const [?]u8)

    // how should this work?
    //
    //
    //
    //

}

const SecretExchange = struct {
    exchange_hash: [32]u8,
    shared_secret: [MlKem768X25519.EncapsulatedSecret.shared_length]u8,

    fn run(io: Io, side: Side, reader: *Io.Reader, writer: *Io.Writer) !SecretExchange {
        // TODO: it would be nice if there were a reader/writer pair that actually tracked the hash as it ran,
        // then we wouldn't have to carefully match each transmission with a `hasher.update(...)`
        var hasher = Sha3_256.init(.{});
        const shared_secret = blk: switch (side) {
            .initiator => {
                var key_pair = try MlKem768X25519.KeyPair.generate(io);
                defer std.crypto.secureZero(u8, std.mem.asBytes(&key_pair));

                const public_key_buf = key_pair.public_key.toBytes();
                hasher.update(&public_key_buf);
                try writer.writeAll(&public_key_buf);
                try writer.flush();

                var ciphertext: [MlKem768X25519.EncapsulatedSecret.ciphertext_length]u8 = undefined;
                try reader.readSliceAll(&ciphertext);
                hasher.update(&ciphertext);

                break :blk try key_pair.secret_key.decaps(&ciphertext);
            },
            .responder => {
                var public_key_buf: [MlKem768X25519.PublicKey.encoded_length]u8 = undefined;
                try reader.readSliceAll(&public_key_buf);
                hasher.update(&public_key_buf);

                const public_key = MlKem768X25519.PublicKey.fromBytes(&public_key_buf);

                var encapsulated_secret = try public_key.encaps(io);
                defer std.crypto.secureZero(std.mem.asBytes(&encapsulated_secret));

                hasher.update(&encapsulated_secret.ciphertext);
                try writer.writeAll(&encapsulated_secret.ciphertext);
                try writer.flush();

                break :blk encapsulated_secret.shared_secret;
            },
        };
        return .{
            .exchange_hash = hasher.finalResult(),
            .shared_secret = shared_secret,
        };
    }
};

const Handshake = struct {
    fn run(
        allocator: std.mem.Allocator,
        io: Io,
        side: Side,
        trust_store: TrustStore,
        reader: *Io.Reader,
        writer: *Io.Writer,
        secret_exchange: *const SecretExchange,
    ) !void {
        // TODO: shouldn't we be communicating this over an encrypted channel?
        _ = allocator;
        switch (side) {
            .initiator => {
                try transmitOurs(io, side, trust_store, writer, secret_exchange);
                try validateTheirs(side, reader, secret_exchange);
            },
            .responder => {
                try validateTheirs(side, reader, secret_exchange);
                try transmitOurs(io, side, trust_store, writer, secret_exchange);
            },
        }
    }

    fn transmitOurs(
        io: Io,
        side: Side,
        trust_store: TrustStore,
        writer: *Io.Writer,
        secret_exchange: *const SecretExchange,
    ) !void {
        const our_handshake_hash = makeHash(side, secret_exchange.exchange_hash, trust_store.device_key.public_key);
        var our_handshake_noise_buf: [32]u8 = undefined;
        try io.randomSecure(&our_handshake_noise_buf);
        const our_handshake_signature = try trust_store.device_key.sign(&our_handshake_hash, our_handshake_noise_buf);

        try writer.writeAll(trust_store.device_key.public_key.toBytes());
        try writer.writeAll(&our_handshake_signature.toBytes());
        try writer.flush();
    }

    fn validateTheirs(side: Side, reader: *Io.Reader, secret_exchange: SecretExchange) !void {
        var their_public_key_buf: [keys.Device.PublicKey.encoded_length]u8 = undefined;
        try reader.readSliceAll(&their_public_key_buf);
        const their_public_key = try keys.Device.PublicKey.fromBytes(their_public_key_buf);

        var their_handshake_signature_buf: [keys.Device.Signature.encoded_length]u8 = undefined;
        try reader.readSliceAll(&their_handshake_signature_buf);
        const their_handshake_signature = keys.Device.Signature.fromBytes(their_handshake_signature_buf);

        const their_handshake_hash = makeHash(side.opposite(), secret_exchange.exchange_hash, their_public_key);
        try their_handshake_signature.verify(their_handshake_hash, their_public_key);
    }

    fn makeHash(
        side: Side,
        exchange_hash: [Sha3_256.digest_length]u8,
        public_key: keys.Device.PublicKey,
    ) [Sha3_256.digest_length]u8 {
        var hasher = Sha3_256.init(.{});
        hasher.update("beelding/handshake/v1");
        hasher.update(@tagName(side));
        hasher.update(&exchange_hash);
        hasher.update(&public_key.toBytes());
        return hasher.finalResult();
    }
};
