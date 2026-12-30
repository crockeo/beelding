const TrustStore = @This();

const std = @import("std");
const Io = std.Io;

const keys = @import("keys.zig");
const UserSignedList = @import("user_signed_list.zig").UserSignedList;

pub const TrustedDevices = UserSignedList(keys.Device.PublicKey, "trusted-devices");
pub const TrustedUsers = UserSignedList(keys.User.PublicKey, "trusted-users");

our_devices: TrustedDevices,
peer_devices_list: []TrustedDevices,
trusted_peer: TrustedUsers,
user_encrypted: keys.UserEncrypted,
user_public_key: keys.User.PublicKey,

pub fn create(
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    device_key: keys.Device.PublicKey,
) !TrustStore {
    var user = keys.User.KeyPair.generate(io);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user));

    const user_encrypted = try keys.UserEncrypted.encrypt(allocator, io, user, passphrase);

    var our_devices = TrustedDevices.empty(&user);
    try our_devices.append(allocator, &user, device_key);

    return .{
        .our_devices = our_devices,
        .peer_devices_list = &.{},
        .trusted_peers = .empty(user),
        .user_encrypted = user_encrypted,
        .user_public_key = user.public_key,
    };
}

pub fn deinit(
    self: *TrustStore,
    allocator: std.mem.Allocator,
) void {
    self.our_devices.deinit(allocator);
    for (self.peer_devices_list) |trusted_devices| {
        trusted_devices.deinit(allocator);
    }
    allocator.free(self.trusted_devices);
    self.trusted_peer.deinit(allocator);
}

pub fn addOurDevice(
    self: *TrustStore,
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    new_trusted_device: keys.Device.PublicKey,
) !void {
    var user = try self.user_encrypted.decrypt(allocator, io, passphrase);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user));
    try self.our_devices.append(allocator, &user, new_trusted_device);
}

pub fn removeOurDevice(
    self: *TrustStore,
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    revoked_device: keys.Device.PublicKey,
) !void {
    var user = try self.user_encrypted.decrypt(allocator, io, passphrase);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user));
    try self.our_devices.remove(allocator, &user, revoked_device);
}

pub fn addTrustedPeer(
    self: *TrustStore,
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    new_trusted_user: keys.User.PublicKey,
) !void {
    var user = try self.user_encrypted.decrypt(allocator, io, passphrase);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user));
    try self.trusted_peer.append(allocator, &user, new_trusted_user);
}

pub fn removeTrustedPeer(
    self: *TrustStore,
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    revoked_user: keys.User.PublicKey,
) !void {
    var user = try self.user_encrypted.decrypt(allocator, io, passphrase);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user));

    const revoked_bytes = revoked_user.toBytes();
    var remaining: usize = 0;
    for (self.peer_devices_list) |devices| {
        if (!std.mem.eql(u8, &devices.signer.toBytes(), &revoked_bytes)) {
            remaining += 1;
        }
    }

    const new_trusted_devices = try allocator.alloc(TrustedDevices, remaining);
    errdefer allocator.free(new_trusted_devices);

    try self.trusted_peer.remove(allocator, &user, revoked_user);

    var i: usize = 0;
    for (self.peer_devices_list) |devices| {
        if (std.mem.eql(u8, &devices.signer.toBytes(), &revoked_bytes)) {
            devices.deinit(allocator);
        } else {
            new_trusted_devices[i] = devices;
            i += 1;
        }
    }
    allocator.free(self.peer_devices_list);
    self.peer_devices_list = new_trusted_devices;
}

pub fn updateTrustedDevices(
    self: *TrustStore,
    allocator: std.mem.Allocator,
    new_trusted_devices: TrustedDevices,
) !void {
    const signer_bytes = new_trusted_devices.signer.toBytes();
    const is_ours = std.mem.eql(u8, &signer_bytes, &self.user_public_key.toBytes());

    if (is_ours) {
        try new_trusted_devices.verify(&.{self.user_public_key});
    } else {
        try new_trusted_devices.verify(self.trusted_peer.list);
    }

    const existing: ?*TrustedDevices = blk: {
        if (is_ours) break :blk &self.our_devices;
        for (self.peer_devices_list) |*devices| {
            if (std.mem.eql(u8, &devices.signer.toBytes(), &signer_bytes)) break :blk devices;
        }
        break :blk null;
    };
    if (existing) |devices| {
        if (new_trusted_devices.version <= devices.version) return;
    }

    var owned_devices = new_trusted_devices;
    owned_devices.list = try allocator.dupe(keys.Device.PublicKey, new_trusted_devices.list);
    errdefer allocator.free(owned_devices.list);

    if (existing) |devices| {
        devices.deinit(allocator);
        devices.* = owned_devices;
        return;
    }

    const new_peer_devices_list = try allocator.alloc(TrustedDevices, self.peer_devices_list.len + 1);
    @memcpy(new_peer_devices_list[0..self.peer_devices_list.len], self.peer_devices_list);
    new_peer_devices_list[new_peer_devices_list.len - 1] = owned_devices;
    allocator.free(self.peer_devices_list);
    self.peer_devices_list = new_peer_devices_list;
}

pub fn trustsDevice(self: *const TrustStore, device: keys.Device.PublicKey) bool {
    for (self.our_devices.list) |our_device| {
        if (std.mem.eql(u8, &our_device.toBytes(), &device.toBytes())) {
            return true;
        }
    }
    for (self.peer_devices_list) |trusted_devices| {
        for (trusted_devices.list) |trusted_device| {
            if (std.mem.eql(u8, &trusted_device.toBytes(), &device.toBytes())) {
                return true;
            }
        }
    }
}

pub fn trustsUser(self: *const TrustStore, user: keys.User.PublicKey) !bool {
    for (self.trusted_peer.list) |trusted_user| {
        if (std.mem.eql(u8, &trusted_user.toBytes(), &user.toBytes())) {
            return true;
        }
    }
}
