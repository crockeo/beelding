const TrustStore = @This();

const std = @import("std");
const Io = std.Io;

const DeviceList = @import("DeviceList.zig");
const keys = @import("keys.zig");

user_encrypted: keys.UserEncrypted,
devices: DeviceList,

/// Creates a TrustStore for the first time.
/// Use this method when a user indicates
/// that they have never used a `beelding` app before,
/// and needs to create a totally new identity.
pub fn create(
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    device_key: keys.Device.PublicKey,
) !TrustStore {
    var user_decrypted = keys.UserDecrypted.KeyPair.generate(io);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user_decrypted));

    const user_encrypted = try keys.UserEncrypted.encrypt(allocator, io, user_decrypted, passphrase);

    const devices: DeviceList = blk: {
        const list = try allocator.alloc(keys.Device.PublicKey, 1);
        list[0] = device_key;
        break :blk .sign(user_decrypted, 0, list);
    };

    return .{
        .user_encrypted = user_encrypted,
        .devices = devices,
    };
}

pub fn deinit(self: *TrustStore, allocator: std.mem.Allocator) void {
    allocator.free(self.devices.list);
}

pub fn addDevice(
    self: *TrustStore,
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    device: keys.Device.PublicKey,
) !void {
    var user_decrypted = try self.user_encrypted.decrypt(allocator, io, passphrase);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user_decrypted));

    try self.devices.verify(&.{user_decrypted.public_key});

    for (self.devices.list) |existing_device| {
        if (std.mem.eql(u8, &existing_device.toBytes(), &device.toBytes())) return;
    }
    const new_devices = try allocator.alloc(keys.Device.PublicKey, self.devices.list.len + 1);
    errdefer allocator.free(new_devices);

    @memcpy(new_devices[0..self.devices.list.len], self.devices.list);
    new_devices[new_devices.len - 1] = device;

    const old_devices = self.devices;
    self.devices = .sign(user_decrypted, old_devices.version + 1, new_devices);
    allocator.free(old_devices.list);
}

pub fn trustsDevice(self: *const TrustStore, device: keys.Device.PublicKey) bool {
    for (self.devices.list) |existing_device| {
        if (std.mem.eql(u8, &existing_device.toBytes(), &device.toBytes())) return true;
    }
    return false;
}
