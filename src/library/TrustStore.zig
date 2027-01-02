const TrustStore = @This();

const std = @import("std");
const Io = std.Io;

const keys = @import("keys.zig");
const UserSignedList = @import("user_signed_list.zig").UserSignedList;

pub const TrustedDevices = UserSignedList(keys.Device.PublicKey, "trusted-devices");
pub const TrustedUsers = UserSignedList(keys.User.PublicKey, "trusted-users");

const FORMAT_VERSION: u8 = 1;

// TODO: make it so you can declare in Nix + load, instead of building it up imperatively

device_key: keys.Device.KeyPair,
mutex: Io.Mutex,
our_devices: TrustedDevices,
peer_devices_list: []TrustedDevices,
trusted_peers: TrustedUsers,
user_encrypted: keys.UserEncrypted,

/// `create` is used to construct a `TrustStore` for the first time,
/// when a user has not used `beelding` before.
pub fn create(
    allocator: std.mem.Allocator,
    io: Io,
    passphrase: []const u8,
    device_key: keys.Device.KeyPair,
) !TrustStore {
    var user = keys.User.KeyPair.generate(io);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&user));

    const user_encrypted = try keys.UserEncrypted.encrypt(allocator, io, user, passphrase);

    var our_devices = TrustedDevices.empty(&user);
    try our_devices.append(allocator, &user, device_key.public_key);

    return .{
        .device_key = device_key,
        .mutex = .init,
        .our_devices = our_devices,
        .peer_devices_list = &.{},
        .trusted_peers = .empty(&user),
        .user_encrypted = user_encrypted,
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
    var format_version_buf: [1]u8 = undefined;
    try reader.readSliceAll(&format_version_buf);
    if (format_version_buf[0] != FORMAT_VERSION) return error.UnsupportedFormatVersion;

    var device_key_bytes: [keys.Device.SecretKey.encoded_length]u8 = undefined;
    try reader.readSliceAll(&device_key_bytes);
    const device_key = try keys.Device.KeyPair.fromSecretKey(try .fromBytes(device_key_bytes));

    var our_devices = try TrustedDevices.load(allocator, reader);
    errdefer our_devices.deinit(allocator);

    var devices_list_len_buf: [2]u8 = undefined;
    try reader.readSliceAll(&devices_list_len_buf);
    const devices_list_len = std.mem.readInt(u16, &devices_list_len_buf, .big);

    const peer_devices_list = try allocator.alloc(TrustedDevices, devices_list_len);
    var success_count: usize = 0;
    errdefer {
        for (0..success_count) |i| {
            peer_devices_list[i].deinit(allocator);
        }
        allocator.free(peer_devices_list);
    }
    for (0..devices_list_len) |i| {
        peer_devices_list[i] = try TrustedDevices.load(allocator, reader);
        success_count = i + 1;
    }

    var trusted_peers = try TrustedUsers.load(allocator, reader);
    errdefer trusted_peers.deinit(allocator);

    var user_encrypted: keys.UserEncrypted = undefined;
    try reader.readSliceAll(std.mem.asBytes(&user_encrypted));

    const user_public_key = try user_encrypted.publicKey();
    try our_devices.verify(&.{user_public_key});
    try trusted_peers.verify(&.{user_public_key});
    for (peer_devices_list) |*devices| {
        try devices.verify(trusted_peers.list);
    }

    return .{
        .device_key = device_key,
        .mutex = .init,
        .our_devices = our_devices,
        .peer_devices_list = peer_devices_list,
        .trusted_peers = trusted_peers,
        .user_encrypted = user_encrypted,
    };
}

pub fn save(self: *TrustStore, io: Io, writer: *Io.Writer) !void {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    const devices_list_len = std.math.cast(u16, self.peer_devices_list.len) orelse return error.TooManyPeers;

    try writer.writeByte(FORMAT_VERSION);
    try writer.writeAll(&self.device_key.secret_key.toBytes());
    try self.our_devices.save(writer);
    try writer.writeInt(u16, devices_list_len, .big);
    for (self.peer_devices_list) |*devices| {
        try devices.save(writer);
    }
    try self.trusted_peers.save(writer);
    try writer.writeAll(std.mem.asBytes(&self.user_encrypted));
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

    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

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

    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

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

    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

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

    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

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
    io: Io,
    new_trusted_devices: TrustedDevices,
) !void {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    const signer_bytes = new_trusted_devices.signer.toBytes();
    const is_ours = std.mem.eql(u8, &signer_bytes, &self.user_encrypted.public_key);

    if (is_ours) {
        try new_trusted_devices.verify(&.{try self.user_encrypted.publicKey()});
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

pub fn trustsDevice(self: *TrustStore, io: Io, device: keys.Device.PublicKey) !bool {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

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

pub fn trustsUser(self: *TrustStore, io: Io, user: keys.User.PublicKey) !bool {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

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
    var user_encrypted: keys.UserEncrypted = undefined;
    user_encrypted.public_key = user.public_key.toBytes();
    return .{
        .device_key = .generate(std.testing.io),
        .mutex = .init,
        .our_devices = .sign(user, 0, &.{}),
        .peer_devices_list = &.{},
        .trusted_peers = .sign(user, 1, trusted_users_owned),
        .user_encrypted = user_encrypted,
    };
}

fn testSave(allocator: std.mem.Allocator, store: *TrustStore) ![]u8 {
    var writer: Io.Writer.Allocating = .init(allocator);
    defer writer.deinit();
    try store.save(std.testing.io, &writer.writer);
    return try writer.toOwnedSlice();
}

fn testLoad(allocator: std.mem.Allocator, bytes: []const u8) !void {
    var reader: Io.Reader = .fixed(bytes);
    var store = try TrustStore.load(allocator, &reader);
    store.deinit(allocator);
}

fn expectLoadError(expected: anyerror, store: *TrustStore) !void {
    const allocator = std.testing.allocator;
    const bytes = try testSave(allocator, store);
    defer allocator.free(bytes);
    try std.testing.expectError(expected, testLoad(allocator, bytes));
}

test "create trusts only the initial device" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const device = keys.Device.KeyPair.generate(io);

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, device);
    defer store.deinit(allocator);

    try std.testing.expect(try store.trustsDevice(io, device.public_key));
    try std.testing.expect(!try store.trustsDevice(io, testDevice()));
    try std.testing.expect(!try store.trustsUser(io, keys.User.KeyPair.generate(io).public_key));
    try std.testing.expectEqual(0, store.peer_devices_list.len);
    try store.our_devices.verify(&.{try store.user_encrypted.publicKey()});
    try store.trusted_peers.verify(&.{try store.user_encrypted.publicKey()});

    const user = try store.user_encrypted.decrypt(allocator, io, TEST_PASSPHRASE);
    try std.testing.expectEqualSlices(u8, &store.user_encrypted.public_key, &user.public_key.toBytes());
}

test "addOurDevice and removeOurDevice update a signed device list" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const first = keys.Device.KeyPair.generate(io);
    const second = testDevice();

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, first);
    defer store.deinit(allocator);
    const created_version = store.our_devices.version;

    try store.addOurDevice(allocator, io, TEST_PASSPHRASE, second);
    try std.testing.expect(try store.trustsDevice(io, first.public_key));
    try std.testing.expect(try store.trustsDevice(io, second));
    try std.testing.expect(store.our_devices.version > created_version);
    try store.our_devices.verify(&.{try store.user_encrypted.publicKey()});
    const added_version = store.our_devices.version;

    try store.removeOurDevice(allocator, io, TEST_PASSPHRASE, first.public_key);
    try std.testing.expect(!try store.trustsDevice(io, first.public_key));
    try std.testing.expect(try store.trustsDevice(io, second));
    try std.testing.expect(store.our_devices.version > added_version);
    try store.our_devices.verify(&.{try store.user_encrypted.publicKey()});
}

test "a wrong passphrase cannot change trust" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const device = keys.Device.KeyPair.generate(io);
    const other_device = testDevice();
    const peer = keys.User.KeyPair.generate(io).public_key;
    const other_peer = keys.User.KeyPair.generate(io).public_key;

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, device);
    defer store.deinit(allocator);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, peer);

    const wrong = "incorrect horse battery staple";
    const expected = error.AuthenticationFailed;
    try std.testing.expectError(expected, store.addOurDevice(allocator, io, wrong, other_device));
    try std.testing.expectError(expected, store.removeOurDevice(allocator, io, wrong, device.public_key));
    try std.testing.expectError(expected, store.addTrustedPeer(allocator, io, wrong, other_peer));
    try std.testing.expectError(expected, store.removeTrustedPeer(allocator, io, wrong, peer));

    try std.testing.expect(try store.trustsDevice(io, device.public_key));
    try std.testing.expect(!try store.trustsDevice(io, other_device));
    try std.testing.expect(try store.trustsUser(io, peer));
    try std.testing.expect(!try store.trustsUser(io, other_peer));
}

test "removeTrustedPeer revokes only that peer and their devices" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const our_device = keys.Device.KeyPair.generate(io);
    const kept_device = testDevice();
    const revoked_device = testDevice();
    const kept = keys.User.KeyPair.generate(io);
    const revoked = keys.User.KeyPair.generate(io);

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, our_device);
    defer store.deinit(allocator);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, revoked.public_key);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, kept.public_key);
    try std.testing.expect(try store.trustsUser(io, revoked.public_key));
    try std.testing.expect(try store.trustsUser(io, kept.public_key));

    const revoked_devices = TrustedDevices.sign(&revoked, 1, &.{revoked_device});
    try store.updateTrustedDevices(allocator, io, revoked_devices);
    try store.updateTrustedDevices(allocator, io, .sign(&kept, 1, &.{kept_device}));
    try std.testing.expect(try store.trustsDevice(io, revoked_device));

    try store.removeTrustedPeer(allocator, io, TEST_PASSPHRASE, revoked.public_key);
    try std.testing.expect(!try store.trustsUser(io, revoked.public_key));
    try std.testing.expect(!try store.trustsDevice(io, revoked_device));
    try std.testing.expect(try store.trustsUser(io, kept.public_key));
    try std.testing.expect(try store.trustsDevice(io, kept_device));
    try std.testing.expect(try store.trustsDevice(io, our_device.public_key));
    try store.trusted_peers.verify(&.{try store.user_encrypted.publicKey()});

    try std.testing.expectError(error.UntrustedUser, store.updateTrustedDevices(allocator, io, revoked_devices));
    try std.testing.expect(!try store.trustsDevice(io, revoked_device));
}

test "updateTrustedDevices replaces our own devices" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const old_device = testDevice();
    const new_device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    try store.updateTrustedDevices(allocator, io, .sign(&user, 1, &.{old_device}));
    try std.testing.expect(try store.trustsDevice(io, old_device));

    try store.updateTrustedDevices(allocator, io, .sign(&user, 2, &.{new_device}));
    try std.testing.expect(!try store.trustsDevice(io, old_device));
    try std.testing.expect(try store.trustsDevice(io, new_device));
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

    try store.updateTrustedDevices(allocator, io, .sign(&alice, 1, &.{alice_old_device}));
    try store.updateTrustedDevices(allocator, io, .sign(&bob, 1, &.{bob_device}));
    try store.updateTrustedDevices(allocator, io, .sign(&alice, 2, &.{alice_new_device}));

    try std.testing.expectEqual(2, store.peer_devices_list.len);
    try std.testing.expect(!try store.trustsDevice(io, alice_old_device));
    try std.testing.expect(try store.trustsDevice(io, alice_new_device));
    try std.testing.expect(try store.trustsDevice(io, bob_device));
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
        try store.updateTrustedDevices(allocator, io, .sign(signer, 2, &.{current_device}));
        for ([_]u64{ 1, 2 }) |version| {
            try store.updateTrustedDevices(allocator, io, .sign(signer, version, &.{ignored_device}));
            try std.testing.expect(try store.trustsDevice(io, current_device));
            try std.testing.expect(!try store.trustsDevice(io, ignored_device));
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
        store.updateTrustedDevices(allocator, io, .sign(&stranger, 1, &.{device})),
    );
    try std.testing.expect(!try store.trustsDevice(io, device));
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
                store.updateTrustedDevices(allocator, io, forged),
            );
        }
    }
    try std.testing.expect(!try store.trustsDevice(io, device));
    try std.testing.expect(!try store.trustsDevice(io, forged_device));
}

test "updateTrustedDevices copies the list it is given" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const device = testDevice();

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    var list = [_]keys.Device.PublicKey{device};
    try store.updateTrustedDevices(allocator, io, .sign(&user, 1, &list));
    list[0] = testDevice();

    try std.testing.expect(try store.trustsDevice(io, device));
    try std.testing.expect(!try store.trustsDevice(io, list[0]));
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
                try store.updateTrustedDevices(allocator, std.testing.io, update);
            }
        }
    }.run, .{ &user, @as([]const TrustedDevices, &.{ first, second }) });
}

test "save and load round trip a store" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const our_device = keys.Device.KeyPair.generate(io);
    const alice = keys.User.KeyPair.generate(io);
    const bob = keys.User.KeyPair.generate(io);
    const alice_devices = [_]keys.Device.PublicKey{ testDevice(), testDevice() };
    const bob_device = testDevice();

    var store = try TrustStore.create(allocator, io, TEST_PASSPHRASE, our_device);
    defer store.deinit(allocator);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, alice.public_key);
    try store.addTrustedPeer(allocator, io, TEST_PASSPHRASE, bob.public_key);
    try store.updateTrustedDevices(allocator, io, .sign(&alice, 1 << 40, &alice_devices));
    try store.updateTrustedDevices(allocator, io, .sign(&bob, 3, &.{bob_device}));

    const bytes = try testSave(allocator, &store);
    defer allocator.free(bytes);
    var reader: Io.Reader = .fixed(bytes);
    var loaded = try TrustStore.load(allocator, &reader);
    defer loaded.deinit(allocator);

    try std.testing.expectEqual(0, reader.bufferedLen());
    try std.testing.expect(try loaded.trustsDevice(io, our_device.public_key));
    for (alice_devices) |device| try std.testing.expect(try loaded.trustsDevice(io, device));
    try std.testing.expect(try loaded.trustsDevice(io, bob_device));
    try std.testing.expect(!try loaded.trustsDevice(io, testDevice()));
    try std.testing.expect(try loaded.trustsUser(io, alice.public_key));
    try std.testing.expect(try loaded.trustsUser(io, bob.public_key));
    try std.testing.expectEqual(store.our_devices.version, loaded.our_devices.version);
    try std.testing.expectEqual(store.trusted_peers.version, loaded.trusted_peers.version);
    try std.testing.expectEqual(2, loaded.peer_devices_list.len);
    try std.testing.expectEqual(1 << 40, loaded.peer_devices_list[0].version);
    try std.testing.expectEqual(3, loaded.peer_devices_list[1].version);

    const resaved = try testSave(allocator, &loaded);
    defer allocator.free(resaved);
    try std.testing.expectEqualSlices(u8, bytes, resaved);

    const new_device = testDevice();
    try loaded.addOurDevice(allocator, io, TEST_PASSPHRASE, new_device);
    try std.testing.expect(try loaded.trustsDevice(io, new_device));
}

test "save and load round trip a store without devices or peers" {
    const allocator = std.testing.allocator;
    const user = keys.User.KeyPair.generate(std.testing.io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    const bytes = try testSave(allocator, &store);
    defer allocator.free(bytes);
    var reader: Io.Reader = .fixed(bytes);
    var loaded = try TrustStore.load(allocator, &reader);
    defer loaded.deinit(allocator);

    try std.testing.expectEqual(0, loaded.our_devices.list.len);
    try std.testing.expectEqual(0, loaded.peer_devices_list.len);
    try std.testing.expectEqual(0, loaded.trusted_peers.list.len);
    try std.testing.expectEqualSlices(u8, &user.public_key.toBytes(), &loaded.user_encrypted.public_key);
}

test "save rejects lists which are too long" {
    const allocator = std.testing.allocator;
    const user = keys.User.KeyPair.generate(std.testing.io);
    const too_long = std.math.maxInt(u16) + 1;

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    var too_many_peers = store;
    too_many_peers.peer_devices_list.len = too_long;
    try std.testing.expectError(error.TooManyPeers, testSave(allocator, &too_many_peers));

    var too_many_devices = store;
    too_many_devices.our_devices.list.len = too_long;
    try std.testing.expectError(error.ListTooLong, testSave(allocator, &too_many_devices));
}

test "load rejects unsupported format versions" {
    const allocator = std.testing.allocator;
    const user = keys.User.KeyPair.generate(std.testing.io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);
    const bytes = try testSave(allocator, &store);
    defer allocator.free(bytes);

    try std.testing.expectEqual(FORMAT_VERSION, bytes[0]);
    for ([_]u8{ 0, FORMAT_VERSION + 1, 255 }) |version| {
        bytes[0] = version;
        try std.testing.expectError(error.UnsupportedFormatVersion, testLoad(allocator, bytes));
    }
}

test "load rejects lists which don't match their signature" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const peer = keys.User.KeyPair.generate(io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{peer.public_key});
    defer store.deinit(allocator);
    try store.updateTrustedDevices(allocator, io, .sign(&peer, 1, &.{testDevice()}));

    var forged_our_devices = store;
    forged_our_devices.our_devices.version += 1;
    try expectLoadError(error.SignatureVerificationFailed, &forged_our_devices);

    var forged_trusted_peers = store;
    forged_trusted_peers.trusted_peers.version += 1;
    try expectLoadError(error.SignatureVerificationFailed, &forged_trusted_peers);

    var forged_peer_devices_list = [_]TrustedDevices{store.peer_devices_list[0]};
    forged_peer_devices_list[0].list = &.{testDevice()};
    var forged_peer_devices = store;
    forged_peer_devices.peer_devices_list = &forged_peer_devices_list;
    try expectLoadError(error.SignatureVerificationFailed, &forged_peer_devices);
}

test "load rejects lists from untrusted users" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const stranger = keys.User.KeyPair.generate(io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{});
    defer store.deinit(allocator);

    var untrusted_our_devices = store;
    untrusted_our_devices.our_devices = .sign(&stranger, 1, &.{testDevice()});
    try expectLoadError(error.UntrustedUser, &untrusted_our_devices);

    var untrusted_trusted_peers = store;
    untrusted_trusted_peers.trusted_peers = .sign(&stranger, 1, &.{stranger.public_key});
    try expectLoadError(error.UntrustedUser, &untrusted_trusted_peers);

    var untrusted_peer_devices_list = [_]TrustedDevices{.sign(&stranger, 1, &.{testDevice()})};
    var untrusted_peer_devices = store;
    untrusted_peer_devices.peer_devices_list = &untrusted_peer_devices_list;
    try expectLoadError(error.UntrustedUser, &untrusted_peer_devices);
}

test "load rejects truncated input" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const peer = keys.User.KeyPair.generate(io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{peer.public_key});
    defer store.deinit(allocator);
    try store.updateTrustedDevices(allocator, io, .sign(&peer, 1, &.{testDevice()}));
    const bytes = try testSave(allocator, &store);
    defer allocator.free(bytes);

    var len: usize = 0;
    while (len < bytes.len) : (len += 499) {
        try std.testing.expectError(error.EndOfStream, testLoad(allocator, bytes[0..len]));
    }
    try std.testing.expectError(error.EndOfStream, testLoad(allocator, bytes[0 .. bytes.len - 1]));
}

test "load does not leak when allocation fails" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const user = keys.User.KeyPair.generate(io);
    const alice = keys.User.KeyPair.generate(io);
    const bob = keys.User.KeyPair.generate(io);

    var store = try testStoreWithoutPassphrase(allocator, &user, &.{ alice.public_key, bob.public_key });
    defer store.deinit(allocator);
    try store.updateTrustedDevices(allocator, io, .sign(&user, 1, &.{testDevice()}));
    try store.updateTrustedDevices(allocator, io, .sign(&alice, 1, &.{testDevice()}));
    try store.updateTrustedDevices(allocator, io, .sign(&bob, 1, &.{testDevice()}));
    const bytes = try testSave(allocator, &store);
    defer allocator.free(bytes);

    try std.testing.checkAllAllocationFailures(allocator, testLoad, .{@as([]const u8, bytes)});
}

// </AI Test Slop Zone>
