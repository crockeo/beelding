const Announcement = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;
const Timestamp = std.Io.Timestamp;

const Transport = @import("interfaces/Transport.zig");

const LABEL = "beelding/announce/2";
const SIGNATURE_WIDTH = Ed25519.Signature.encoded_length;

public_key: Ed25519.PublicKey,
announced_at: Timestamp,
transports: []const Transport.Definition,

pub fn encode(self: Announcement, allocator: std.mem.Allocator, io: Io, key_pair: Ed25519.KeyPair) ![]const u8 {
    var writer = Io.Writer.Allocating.init(allocator);
    defer writer.deinit();

    try writer.writer.splatByteAll(0, SIGNATURE_WIDTH);
    try std.json.Stringify.value(self, .{}, &writer.writer);

    const signature = blk: {
        var signer = try key_pair.signer(null, io);
        signer.update(LABEL);
        signer.update(writer.written()[SIGNATURE_WIDTH..]);
        break :blk signer.finalize();
    };
    writer.written()[0..SIGNATURE_WIDTH].* = signature.toBytes();

    return try writer.toOwnedSlice();
}

pub fn decode_leaky(allocator: std.mem.Allocator, bytes: []const u8) !Announcement {
    if (bytes.len < SIGNATURE_WIDTH) {
        return error.InvalidAnnouncement;
    }
    const payload = bytes[SIGNATURE_WIDTH..];
    const self = try std.json.parseFromSliceLeaky(Announcement, allocator, payload, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    });

    var verifier = try Ed25519.Signature.fromBytes(bytes[0..SIGNATURE_WIDTH].*).verifier(self.public_key);
    verifier.update(LABEL);
    verifier.update(payload);
    try verifier.verify();

    return self;
}
