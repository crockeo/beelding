const DeviceList = @This();

const std = @import("std");

const keys = @import("keys.zig");

const CONTEXT = "beelding/device-list/v1";

signer: keys.UserDecrypted.PublicKey,
version: u64,
list: []const keys.Device.PublicKey,
signature: keys.UserDecrypted.Signature,

pub fn sign(
    user: keys.UserDecrypted.KeyPair,
    version: u64,
    devices: []const keys.Device.PublicKey,
) DeviceList {
    var signer = user.signerWithContext(null, CONTEXT) catch unreachable;
    {
        var version_bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &version_bytes, version, .big);
        signer.update(&version_bytes);
    }
    for (devices) |device| {
        signer.update(&device.toBytes());
    }
    return .{
        .signer = user.public_key,
        .version = version,
        .list = devices,
        .signature = signer.finalize(),
    };
}

pub fn verify(
    self: *const DeviceList,
    trusted_users: []const keys.UserDecrypted.PublicKey,
) error{ SignatureVerificationFailed, UntrustedUser }!void {
    blk: {
        for (trusted_users) |trusted_user| {
            if (std.mem.eql(u8, &trusted_user.toBytes(), &self.signer.toBytes())) {
                break :blk;
            }
        }
        return error.UntrustedUser;
    }
    var verifier = self.signature.verifierWithContext(self.signer, CONTEXT) catch unreachable;
    {
        var version_bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &version_bytes, self.version, .big);
        verifier.update(&version_bytes);
    }
    for (self.list) |device| {
        verifier.update(&device.toBytes());
    }
    try verifier.verify();
}

test "DeviceList -- sign and verify" {
    const io = std.testing.io;
    const cerek = keys.UserDecrypted.KeyPair.generate(io);
    const veronica = keys.UserDecrypted.KeyPair.generate(io);
    const laptop = keys.Device.KeyPair.generate(io);

    const valid = sign(cerek, 1, &.{laptop.public_key});
    try valid.verify(&.{ veronica.public_key, cerek.public_key });
    try std.testing.expectError(error.UntrustedUser, valid.verify(&.{veronica.public_key}));

    var forged = sign(veronica, 1, &.{laptop.public_key});
    forged.signer = cerek.public_key;
    try std.testing.expectError(error.SignatureVerificationFailed, forged.verify(&.{cerek.public_key}));

    var changed_version = valid;
    changed_version.version = 2;
    try std.testing.expectError(error.SignatureVerificationFailed, changed_version.verify(&.{cerek.public_key}));

    var changed_devices = valid;
    changed_devices.list = &.{};
    try std.testing.expectError(error.SignatureVerificationFailed, changed_devices.verify(&.{cerek.public_key}));
}
