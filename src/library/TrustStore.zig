const TrustStore = @This();

const std = @import("std");
const Io = std.Io;

const keys = @import("keys.zig");
const UserSignedList = @import("user_signed_list.zig").UserSignedList;

pub const TrustedDevices = UserSignedList(keys.Device.PublicKey, "trusted-devices");
pub const TrustedUsers = UserSignedList(keys.User.PublicKey, "trusted-users");

// TODO: add locking around mutations, so this is safe cross-thread

our_devices: TrustedDevices,
peer_devices_list: []TrustedDevices,
trusted_peers: TrustedUsers,
user_encrypted: keys.UserEncrypted,
user_public_key: keys.User.PublicKey,

/// `create` is used to construct a `TrustStore` for the first time,
/// when a user has not used `beelding` before.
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
        .trusted_peers = .empty(&user),
        .user_encrypted = user_encrypted,
        .user_public_key = user.public_key,
    };
}

/// `join` is used to construct a `TrustStore` when one has previously used `beelding`,
///  but not on the device that the current instance is running from.
pub fn join(
    allocator: std.mem.Allocator,
    io: Io,
    user_encrypted: keys.UserEncrypted,
    passphrase: []const u8,
) !TrustStore {
    _ = allocator;
    _ = io;
    _ = user_encrypted;
    _ = passphrase;
    @panic("TODO");
}

/// `load` is used to construct a `TrustStore` from its serialized form on disk.
/// This should be called when loading `beelding` on a device which
/// has run `beelding` previously.
pub fn load(allocator: std.mem.Allocator, reader: *Io.Reader) !TrustStore {
    _ = allocator;
    _ = reader;
    @panic("TODO");
}

pub fn save(self: *const TrustStore, writer: *Io.Writer) !void {
    _ = self;
    _ = writer;
    @panic("TODO");
}

pub fn deinit(
    self: *TrustStore,
    allocator: std.mem.Allocator,
) void {
    self.our_devices.deinit(allocator);
    for (self.peer_devices_list) |*trusted_devices| {
        trusted_devices.deinit(allocator);
    }
    allocator.free(self.peer_devices_list);
    self.trusted_peers.deinit(allocator);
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
    try self.trusted_peers.append(allocator, &user, new_trusted_user);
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

    try self.trusted_peers.remove(allocator, &user, revoked_user);

    var i: usize = 0;
    for (self.peer_devices_list) |*devices| {
        if (std.mem.eql(u8, &devices.signer.toBytes(), &revoked_bytes)) {
            devices.deinit(allocator);
        } else {
            new_trusted_devices[i] = devices.*;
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
        try new_trusted_devices.verify(self.trusted_peers.list);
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
    return false;
}

pub fn trustsUser(self: *const TrustStore, user: keys.User.PublicKey) bool {
    for (self.trusted_peers.list) |trusted_user| {
        if (std.mem.eql(u8, &trusted_user.toBytes(), &user.toBytes())) {
            return true;
        }
    }
    return false;
}

// <AI Test Slop Zone>

const TEST_PASSPHRASE = "correct horse battery staple";

fn testDevice() keys.Device.PublicKey {
    return keys.Device.KeyPair.generate(std.testing.io).public_key;
}

fn testStoreWithoutPassphrase(
    allocator: std.mem.Allocator,
    user: *const keys.User.KeyPair,
    trusted_users: []const keys.User.PublicKey,
) !TrustStore {
    const trusted_users_owned = try allocator.dupe(keys.User.PublicKey, trusted_users);
    return .{
        .our_devices = .sign(user, 0, &.{}),
        .peer_devices_list = &.{},
        .trusted_peers = .sign(user, 1, trusted_users_owned),
        .user_encrypted = undefined,
        .user_public_key = user.public_key,
    };
}

test "create trusts only the initial device" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const device = testDevice();

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, device);
    defer store.deinit(allocator);

    try std.testing.expect(store.trustsDevice(device));
    try std.testing.expect(!store.trustsDevice(testDevice()));
    try std.testing.expect(!store.trustsUser(keys.User.KeyPair.generate(io).public_key));
    try std.testing.expectEqual(0, store.peer_devices_list.len);
    try store.our_devices.verify(&.{store.user_public_key});
    try store.trusted_peers.verify(&.{store.user_public_key});

    const user = try store.user_encrypted.decrypt(allocator, io, TEST_PASSPHRASE);
    try std.testing.expectEqualSlices(u8, &store.user_public_key.toBytes(), &user.public_key.toBytes());
}

test "addOurDevice and removeOurDevice update a signed device list" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const first = testDevice();
    const second = testDevice();

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, first);
    defer store.deinit(allocator);
    const created_version = store.our_devices.version;

    try store.addOurDevice(allocator, io, TEST_PASSPHRASE, second);
    try std.testing.expect(store.trustsDevice(first));
    try std.testing.expect(store.trustsDevice(second));
    try std.testing.expect(store.our_devices.version > created_version);
    try store.our_devices.verify(&.{store.user_public_key});
    const added_version = store.our_devices.version;

    try store.removeOurDevice(allocator, io, TEST_PASSPHRASE, first);
    try std.testing.expect(!store.trustsDevice(first));
    try std.testing.expect(store.trustsDevice(second));
    try std.testing.expect(store.our_devices.version > added_version);
    try store.our_devices.verify(&.{store.user_public_key});
}

test "a wrong passphrase cannot change trust" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const device = testDevice();
    const other_device = testDevice();
    const peer = keys.User.KeyPair.generate(io).public_key;
    const other_peer = keys.User.KeyPair.generate(io).public_key;

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, device);
    defer store.deinit(allocator);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, peer);

    const wrong = "incorrect horse battery staple";
    const expected = error.AuthenticationFailed;
    try std.testing.expectError(expected, store.addOurDevice(allocator, io, wrong, other_device));
    try std.testing.expectError(expected, store.removeOurDevice(allocator, io, wrong, device));
    try std.testing.expectError(expected, store.addTrustedPeer(allocator, io, wrong, other_peer));
    try std.testing.expectError(expected, store.removeTrustedPeer(allocator, io, wrong, peer));

    try std.testing.expect(store.trustsDevice(device));
    try std.testing.expect(!store.trustsDevice(other_device));
    try std.testing.expect(store.trustsUser(peer));
    try std.testing.expect(!store.trustsUser(other_peer));
}

test "removeTrustedPeer revokes only that peer and their devices" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const our_device = testDevice();
    const kept_device = testDevice();
    const revoked_device = testDevice();
    const kept = keys.User.KeyPair.generate(io);
    const revoked = keys.User.KeyPair.generate(io);

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, our_device);
    defer store.deinit(allocator);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, revoked.public_key);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, kept.public_key);
    try std.testing.expect(store.trustsUser(revoked.public_key));
    try std.testing.expect(store.trustsUser(kept.public_key));

    const revoked_devices = TrustedDevices.sign(&revoked, 1, &.{revoked_device});
    try store.updateTrustedDevices(allocator, revoked_devices);
    try store.updateTrustedDevices(allocator, .sign(&kept, 1, &.{kept_device}));
    try std.testing.expect(store.trustsDevice(revoked_device));

    try store.removeTrustedPeer(allocator, io, TEST_PASSPHRASE, revoked.public_key);
    try std.testing.expect(!store.trustsUser(revoked.public_key));
    try std.testing.expect(!store.trustsDevice(revoked_device));
    try std.testing.expect(store.trustsUser(kept.public_key));
    try std.testing.expect(store.trustsDevice(kept_device));
    try std.testing.expect(store.trustsDevice(our_device));
    try store.trusted_peers.verify(&.{store.user_public_key});

    try std.testing.expectError(error.UntrustedUser, store.updateTrustedDevices(allocator, revoked_devices));
    try std.testing.expect(!store.trustsDevice(revoked_device));
}

test "updateTrustedDevices replaces our own devices" {
    const allocator = std.testing.allocator;
    const user = keys.User.KeyPair.generate(std.testing.io);
    const old_device = testDevice();
    const new_device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    try store.updateTrustedDevices(allocator, .sign(&user, 1, &.{old_device}));
    try std.testing.expect(store.trustsDevice(old_device));

    try store.updateTrustedDevices(allocator, .sign(&user, 2, &.{new_device}));
    try std.testing.expect(!store.trustsDevice(old_device));
    try std.testing.expect(store.trustsDevice(new_device));
    try std.testing.expectEqual(0, store.peer_devices_list.len);
}

test "updateTrustedDevices tracks each peer separately" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const alice = keys.User.KeyPair.generate(io);
    const bob = keys.User.KeyPair.generate(io);
    const alice_old_device = testDevice();
    const alice_new_device = testDevice();
    const bob_device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{ alice.public_key, bob.public_key });
    defer store.deinit(allocator);

    try store.updateTrustedDevices(allocator, .sign(&alice, 1, &.{alice_old_device}));
    try store.updateTrustedDevices(allocator, .sign(&bob, 1, &.{bob_device}));
    try store.updateTrustedDevices(allocator, .sign(&alice, 2, &.{alice_new_device}));

    try std.testing.expectEqual(2, store.peer_devices_list.len);
    try std.testing.expect(!store.trustsDevice(alice_old_device));
    try std.testing.expect(store.trustsDevice(alice_new_device));
    try std.testing.expect(store.trustsDevice(bob_device));
    try std.testing.expectEqual(0, store.our_devices.list.len);
}

test "updateTrustedDevices ignores versions which aren't newer" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const peer = keys.User.KeyPair.generate(io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{peer.public_key});
    defer store.deinit(allocator);

    for ([_]*const keys.User.KeyPair{ &user, &peer }) |signer| {
        const current_device = testDevice();
        const ignored_device = testDevice();
        try store.updateTrustedDevices(allocator, .sign(signer, 2, &.{current_device}));
        for ([_]u64{ 1, 2 }) |version| {
            try store.updateTrustedDevices(allocator, .sign(signer, version, &.{ignored_device}));
            try std.testing.expect(store.trustsDevice(current_device));
            try std.testing.expect(!store.trustsDevice(ignored_device));
        }
    }
}

test "updateTrustedDevices rejects lists from untrusted users" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const stranger = keys.User.KeyPair.generate(io);
    const device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    try std.testing.expectError(
        error.UntrustedUser,
        store.updateTrustedDevices(allocator, .sign(&stranger, 1, &.{device})),
    );
    try std.testing.expect(!store.trustsDevice(device));
}

test "updateTrustedDevices rejects lists which don't match their signature" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const peer = keys.User.KeyPair.generate(io);
    const stranger = keys.User.KeyPair.generate(io);
    const device = testDevice();
    const forged_device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{peer.public_key});
    defer store.deinit(allocator);

    for ([_]*const keys.User.KeyPair{ &user, &peer }) |signer| {
        var forged_list = TrustedDevices.sign(signer, 1, &.{device});
        forged_list.list = &.{forged_device};

        var forged_version = TrustedDevices.sign(signer, 1, &.{device});
        forged_version.version = 2;

        var forged_signer = TrustedDevices.sign(&stranger, 1, &.{device});
        forged_signer.signer = signer.public_key;

        for ([_]TrustedDevices{ forged_list, forged_version, forged_signer }) |forged| {
            try std.testing.expectError(
                error.SignatureVerificationFailed,
                store.updateTrustedDevices(allocator, forged),
            );
        }
    }
    try std.testing.expect(!store.trustsDevice(device));
    try std.testing.expect(!store.trustsDevice(forged_device));
}

test "updateTrustedDevices copies the list it is given" {
    const allocator = std.testing.allocator;
    const user = keys.User.KeyPair.generate(std.testing.io);
    const device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    var list = [_]keys.Device.PublicKey{device};
    try store.updateTrustedDevices(allocator, .sign(&user, 1, &list));
    list[0] = testDevice();

    try std.testing.expect(store.trustsDevice(device));
    try std.testing.expect(!store.trustsDevice(list[0]));
}

test "updateTrustedDevices does not leak when allocation fails" {
    const user = keys.User.KeyPair.generate(std.testing.io);
    const peer = keys.User.KeyPair.generate(std.testing.io);
    const first = TrustedDevices.sign(&peer, 1, &.{testDevice()});
    const second = TrustedDevices.sign(&peer, 2, &.{testDevice()});

    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(
            allocator: std.mem.Allocator,
            store_user: *const keys.User.KeyPair,
            updates: []const TrustedDevices,
        ) !void {
            var store = try testStoreWithoutPassphrase(allocator, store_user, &.{updates[0].signer});
            defer store.deinit(allocator);
            for (updates) |update| {
                try store.updateTrustedDevices(allocator, update);
            }
        }
    }.run, .{ &user, @as([]const TrustedDevices, &.{ first, second }) });
}

// </AI Test Slop Zone>
