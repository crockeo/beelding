const Profile = @This();

const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;

const SECRET_KEY_WIDTH = 64;

key_pair: Ed25519.KeyPair,
trusted_public_keys: []const Ed25519.PublicKey,

/// Loads a machine's `Profile`, if it exists.
/// Otherwise generate a fresh profile and save its private key to `private_key_path`.
pub fn load_or_generate(
    io: Io,
    private_key_path: []const u8,
    trusted_public_keys: []const Ed25519.PublicKey,
) !Profile {
    return .{
        .key_pair = try load_or_create_keypair(io, private_key_path),
        .trusted_public_keys = trusted_public_keys,
    };
}

fn load_or_create_keypair(io: Io, private_key_path: []const u8) !Ed25519.KeyPair {
    if (try load_key_pair(io, private_key_path)) |key_pair| {
        return key_pair;
    }
    const key_pair = Ed25519.KeyPair.generate(io);
    try save_key_pair(io, private_key_path, key_pair);
    return key_pair;
}

fn load_key_pair(io: Io, private_key_path: []const u8) !?Ed25519.KeyPair {
    var file = Io.Dir.openFileAbsolute(io, private_key_path, .{}) catch |err| {
        if (err == error.FileNotFound) {
            return null;
        }
        return err;
    };
    defer file.close(io);

    var read_buf: [SECRET_KEY_WIDTH]u8 = undefined;
    var reader = file.reader(io, &read_buf);

    const secret_key_bytes = try reader.interface.take(SECRET_KEY_WIDTH);
    const secret_key = try Ed25519.SecretKey.fromBytes(secret_key_bytes[0..SECRET_KEY_WIDTH].*);
    return try Ed25519.KeyPair.fromSecretKey(secret_key);
}

fn save_key_pair(io: Io, private_key_path: []const u8, key_pair: Ed25519.KeyPair) !void {
    if (std.fs.path.dirname(private_key_path)) |private_key_dir| {
        try Io.Dir.cwd().createDirPath(io, private_key_dir);
    }
    var file = try Io.Dir.createFileAbsolute(
        io,
        private_key_path,
        .{ .permissions = .fromMode(0o600) },
    );
    defer file.close(io);

    var write_buf: [SECRET_KEY_WIDTH]u8 = undefined;
    var writer = file.writer(io, &write_buf);
    try writer.interface.writeAll(&key_pair.secret_key.toBytes());
    try writer.interface.flush();
}
