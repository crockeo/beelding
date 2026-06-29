const Discovery = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const Config = @import("Config.zig");
const Profile = @import("Profile.zig");

pub const Error = error{} || std.mem.Allocator.Error;

const Packet = struct {
    // Generated from /dev/urandom
    const MAGIC_BYTES = [_]u8{
        11,  242, 216, 230, 182, 53,  140, 51,
        241, 176, 244, 85,  128, 166, 213, 4,
        86,  70,  8,   214, 228, 49,  253, 231,
        116, 182, 113, 237, 69,  72,  3,   88,
        120, 238, 180, 187, 47,  11,  178, 137,
        207, 201, 88,  232, 126, 126, 142, 62,
        178, 116, 94,  80,  35,  196, 243, 2,
        244, 241, 233, 78,  34,  150, 250, 54,
    };

    const SIZE = MAGIC_BYTES.len + @sizeOf(Ed25519.PublicKey);

    public_key: Ed25519.PublicKey,

    fn from_buf(buf: []const u8) !Packet {
        if (buf.len != SIZE) {
            return error.InvalidDiscoveryPacket;
        }
        if (!std.mem.eql(u8, buf[0..MAGIC_BYTES.len], &MAGIC_BYTES)) {
            return error.InvalidDiscoveryPacket;
        }
        return .{
            .public_key = Ed25519.PublicKey.fromBytes(
                buf[MAGIC_BYTES.len .. MAGIC_BYTES.len + @sizeOf(Ed25519.PublicKey)].*,
            ) catch return error.InvalidDiscoveryPacket,
        };
    }

    fn to_buf(self: Packet) [SIZE]u8 {
        var buf: [SIZE]u8 = undefined;
        {
            var our_writer = Io.Writer.fixed(&buf);
            our_writer.writeAll(&MAGIC_BYTES) catch unreachable;
            our_writer.writeAll(&self.public_key.toBytes()) catch unreachable;
        }
        return buf;
    }
};

pub const Broadcaster = struct {
    pub const VTable = struct {
        broadcast: *const fn (b: *Broadcaster, io: Io) Error!void,
    };
    vtable: *const VTable,

    pub fn broadcast(self: *Broadcaster, io: Io) Error!void {
        return self.vtable.broadcast(self, io);
    }
};

pub const Listener = struct {
    pub const VTable = struct {
        listen: *const fn (b: *Broadcaster, io: Io) Error!void,
        shutdown: *const fn (b: *Broadcaster, io: Io) Error!void,
        active_peers: *const fn (b: *Broadcaster, allocator: std.mem.Allocator) Error![]const Peer,
    };
    vtable: *const VTable,

    pub fn listen(self: *Listener, io: Io) Error!void {
        return self.vtable.listen(self, io);
    }

    pub fn shutdown(self: *Listener, io: Io) Error!void {
        return self.vtable.shutdown(self, io);
    }

    pub fn active_peers(self: *Listener, allocator: std.mem.Allocator) Error![]const Peer {
        return self.vtable.active_peers(self, allocator);
    }
};

pub const Peer = struct {
    pub const VTable = struct {
        dial: *const fn (p: *Peer, io: Io) Error!Stream,
    };
    vtable: *const VTable,

    pub fn dial(self: *Peer, io: Io) Error!Stream {
        return self.vtable.dial(self, io);
    }
};

pub const Stream = struct {
    pub const VTable = struct {
        close: *const fn (s: *Stream, io: Io) void,
    };
    vtable: *const VTable,

    reader: Io.Reader,
    writer: Io.writer,
};

allocator: std.mem.Allocator,
broadcasters: []const Broadcaster,
config: Config,
listeners: []const Listener,
peer_array: std.ArrayList(Peer),
profile: Profile,

pub fn init(
    allocator: std.mem.Allocator,
    io: Io,
    config: Config,
    profile: Profile,
    broadcasters: []const Broadcaster,
    listeners: []const Listener,
) Discovery {
    _ = io;
    return .{
        .allocator = allocator,
        .broadcasters = broadcasters,
        .config = config,
        .listeners = listeners,
        .peer_array = .empty,
        .profile = profile,
    };
}

pub fn deinit(self: *Discovery) void {
    self.peer_array.deinit(self.allocator);
}

pub fn peers(self: *const Discovery, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const Peer {
    return try allocator.dupe(Peer, self.peer_array.items);
}
