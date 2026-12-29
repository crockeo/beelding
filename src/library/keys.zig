const std = @import("std");
const Io = std.Io;
const argon2 = std.crypto.pwhash.argon2;

pub const Device = std.crypto.sign.Ed25519;
pub const Passphrase = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
pub const Space = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
pub const User = std.crypto.sign.mldsa.MLDSA65;

pub const EncryptedUser = extern struct {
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
    ) !EncryptedUser {
        var self: EncryptedUser = undefined;
        io.random(&self.salt);
        io.random(&self.nonce);

        var key = try derive_key(allocator, io, passphrase, &self.salt);
        defer std.crypto.secureZero(u8, &key);

        var plaintext = user.secret_key.toBytes();
        defer std.crypto.secureZero(u8, &plaintext);

        Passphrase.encrypt(&self.ciphertext, &self.tag, &plaintext, CONTEXT, self.nonce, key);
        return self;
    }

    pub fn decrypt(
        self: *const EncryptedUser,
        allocator: std.mem.Allocator,
        io: Io,
        passphrase: []const u8,
    ) !User.KeyPair {
        var key = try derive_key(allocator, io, passphrase, &self.salt);
        defer std.crypto.secureZero(u8, &key);

        var plaintext: [User.SecretKey.encoded_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &plaintext);

        try Passphrase.decrypt(&plaintext, &self.ciphertext, self.tag, CONTEXT, self.nonce, key);
        return try User.KeyPair.fromSecretKey(try User.SecretKey.fromBytes(plaintext));
    }

    fn derive_key(
        allocator: std.mem.Allocator,
        io: Io,
        passphrase: []const u8,
        salt: []const u8,
    ) ![Passphrase.key_length]u8 {
        var key: [Passphrase.key_length]u8 = undefined;
        try argon2.kdf(allocator, &key, passphrase, salt, .moderate_2id, .argon2id, io);
        return key;
    }
};
