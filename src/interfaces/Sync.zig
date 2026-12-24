const Sync = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const Profile = @import("../Profile.zig");
const Storage = @import("Storage.zig");

vtable: *const VTable,

pub const Error = anyerror;

pub const VTable = struct {
    definition: *const fn (s: *Sync) Definition,
    listen: *const fn (s: *Sync, io: Io, context: Context) Error!void,
    sync: *const fn (s: *Sync, io: Io, context: Context, peer: Peer) Error!void,
};

pub fn definition(self: *Sync) Definition {
    return self.vtable.definition(self);
}

pub fn listen(self: *Sync, io: Io, context: Context) Error!void {
    return self.vtable.listen(self, io, context);
}

pub fn sync(self: *Sync, io: Io, context: Context, peer: Peer) Error!void {
    return self.vtable.sync(self, io, context, peer);
}

pub const Definition = struct {
    id: []const u8,
    params: []const u8,
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    profile: Profile,
    storage: *Storage,
};

pub const Peer = struct {
    public_key: Ed25519.PublicKey,
    definition: Definition,
    source: ?Io.net.IpAddress,
};
