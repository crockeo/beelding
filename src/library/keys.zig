const builtin = @import("builtin");
const std = @import("std");
const Io = std.Io;
const argon2 = std.crypto.pwhash.argon2;

/// Represents an individual device.
pub const Device = std.crypto.sign.Ed25519;

/// The passphrase used to encrypt `User` -> `UserEncrypted`,
/// and decrypt `UserEncrypted` -> `User`.
pub const Passphrase = std.crypto.aead.chacha_poly.XChaCha20Poly1305;

/// Currently unused. Will eventually be used
/// to encrypt segments of data at rest.
pub const Space = std.crypto.aead.chacha_poly.XChaCha20Poly1305;

/// Used for encrypting transmission over the wire
/// when syncing data between machines.
pub const Transmission = std.crypto.kem.hybrid.MlKem768X25519;

/// Represent the owner of one or more devices.
pub const User = std.crypto.sign.mldsa.MLDSA65;

/// Represents a `User`, but encrypted using a `Passphrase`.
pub const UserEncrypted = extern struct {
    const CONTEXT = "beelding/encrypted-user/v1";

    salt: [16]u8,
    nonce: [Passphrase.nonce_length]u8,
    tag: [Passphrase.tag_length]u8,
    ciphertext: [User.SecretKey.encoded_length]u8,

    pub fn encrypt(
        allocator: std.mem.Allocator,
        io: Io,
        user: User.KeyPair,
        passphrase: []const u8,
    ) !UserEncrypted {
        var self: UserEncrypted = undefined;
        io.random(&self.salt);
        io.random(&self.nonce);

        var key = try deriveKey(allocator, io, passphrase, &self.salt);
        defer std.crypto.secureZero(u8, &key);

        var plaintext = user.secret_key.toBytes();
        defer std.crypto.secureZero(u8, &plaintext);

        Passphrase.encrypt(&self.ciphertext, &self.tag, &plaintext, CONTEXT, self.nonce, key);
        return self;
    }

    pub fn decrypt(
        self: *const UserEncrypted,
        allocator: std.mem.Allocator,
        io: Io,
        passphrase: []const u8,
    ) !User.KeyPair {
        var key = try deriveKey(allocator, io, passphrase, &self.salt);
        defer std.crypto.secureZero(u8, &key);

        var plaintext: [User.SecretKey.encoded_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &plaintext);

        try Passphrase.decrypt(&plaintext, &self.ciphertext, self.tag, CONTEXT, self.nonce, key);
        return try User.KeyPair.fromSecretKey(try User.SecretKey.fromBytes(plaintext));
    }

    fn deriveKey(
        allocator: std.mem.Allocator,
        io: Io,
        passphrase: []const u8,
        salt: []const u8,
    ) ![Passphrase.key_length]u8 {
        var key: [Passphrase.key_length]u8 = undefined;
        const params: argon2.Params = if (builtin.is_test) .{ .t = 1, .m = 8, .p = 1 } else .moderate_2id;
        try argon2.kdf(allocator, &key, passphrase, salt, params, .argon2id, io);
        return key;
    }
};
