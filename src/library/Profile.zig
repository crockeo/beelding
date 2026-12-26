const Profile = @This();

const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;

const openssh = @import("openssh.zig");

key_pair: Ed25519.KeyPair,
trusted_public_keys: []const Ed25519.PublicKey,

pub fn load(
    io: Io,
    private_key_path: []const u8,
    trusted_public_keys: []const Ed25519.PublicKey,
) !Profile {
    return .{
        .key_pair = try load_key_pair(io, private_key_path) orelse return error.MissingPrivateKey,
        .trusted_public_keys = trusted_public_keys,
    };
}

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

pub fn trusts(self: Profile, public_key: Ed25519.PublicKey) bool {
    const key = public_key.toBytes();
    if (std.mem.eql(u8, &key, &self.key_pair.public_key.toBytes())) {
        return true;
    }
    for (self.trusted_public_keys) |trusted_public_key| {
        if (std.mem.eql(u8, &key, &trusted_public_key.toBytes())) return true;
    }
    return false;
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
    var read_buf: [8192]u8 = undefined;
    const contents = Io.Dir.cwd().readFile(io, private_key_path, &read_buf) catch |err| {
        if (err == error.FileNotFound) {
            return null;
        }
        return err;
    };

    return try openssh.parse_private_key(contents);
}

fn save_key_pair(io: Io, private_key_path: []const u8, key_pair: Ed25519.KeyPair) !void {
    var atomic_file = try Io.Dir.cwd().createFileAtomic(
        io,
        private_key_path,
        .{ .permissions = .fromMode(0o600), .make_path = true },
    );
    defer atomic_file.deinit(io);

    var write_buf: [1024]u8 = undefined;
    var writer = atomic_file.file.writer(io, &write_buf);
    try openssh.write_private_key(io, &writer.interface, key_pair);
    try writer.interface.flush();
    try atomic_file.file.sync(io);
    try atomic_file.link(io);
}
