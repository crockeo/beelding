const std = @import("std");
const Io = std.Io;

const keys = @import("keys.zig");

pub fn UserSignedList(comptime T: type, comptime name: []const u8) type {
    if (name.len + "beelding//v1".len >= 256) @compileError("Name is too long.");
    const CONTEXT = std.fmt.comptimePrint("beelding/{s}/v1", .{name});

    return struct {
        const Self = @This();

        list: []const T,
        signature: keys.User.Signature,
        signer: keys.User.PublicKey,
        version: usize,

        pub fn empty(user: *const keys.User.KeyPair) Self {
            return .sign(user, 0, &.{});
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            allocator.free(self.list);
        }

        pub fn sign(
            user: *const keys.User.KeyPair,
            version: u64,
            list: []const T,
        ) Self {
            var signer = user.signerWithContext(null, CONTEXT) catch unreachable;
            {
                var version_bytes: [8]u8 = undefined;
                std.mem.writeInt(u64, &version_bytes, version, .big);
                signer.update(&version_bytes);
            }
            for (list) |element| {
                signer.update(&element.toBytes());
            }
            return .{
                .signer = user.public_key,
                .version = version,
                .list = list,
                .signature = signer.finalize(),
            };
        }

        pub fn verify(
            self: *const Self,
            trusted_users: []const keys.User.PublicKey,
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

        pub fn append(
            self: *Self,
            allocator: std.mem.Allocator,
            user: *const keys.User.KeyPair,
            new_element: T,
        ) !void {
            try self.verify(&.{user.public_key});

            for (self.list) |element| {
                if (std.mem.eql(u8, &element.toBytes(), &new_element.toBytes())) {
                    return;
                }
            }

            var new_list = try allocator.alloc(T, self.list.len + 1);
            errdefer allocator.free(new_list);
            @memcpy(new_list[0..self.list.len], self.list);
            new_list[new_list.len - 1] = new_element;

            const old_list = self.list;
            self.* = .sign(user, self.version + 1, new_list);
            allocator.free(old_list);
        }

        pub fn remove(
            self: *Self,
            allocator: std.mem.Allocator,
            user: *const keys.User.KeyPair,
            revoked_element: T,
        ) !void {
            try self.verify(&.{user.public_key});

            var remaining: usize = 0;
            for (self.list) |element| {
                if (!std.mem.eql(u8, &element.toBytes(), &revoked_element.toBytes())) {
                    remaining += 1;
                }
            }
            if (remaining == self.list.len) return;

            const new_list = try allocator.alloc(T, remaining);
            errdefer allocator.free(new_list);
            var i: usize = 0;
            for (self.list) |element| {
                if (!std.mem.eql(u8, &element.toBytes(), &revoked_element.toBytes())) {
                    new_list[i] = element;
                    i += 1;
                }
            }

            const old_list = self.list;
            self.* = .sign(user, self.version + 1, new_list);
            allocator.free(old_list);
        }
    };
}
