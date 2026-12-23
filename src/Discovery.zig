const Discovery = @This();

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const Config = @import("Config.zig");
const Profile = @import("Profile.zig");

pub const Error =
    Io.ConcurrentError ||
    Io.net.IpAddress.ConnectError ||
    Io.net.Socket.SendError ||
    std.mem.Allocator.Error ||
    error{
        InvalidDiscoveryPacket,
    };

pub const Packet = struct {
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

    pub const SIZE = MAGIC_BYTES.len + Ed25519.PublicKey.encoded_length + @sizeOf(u16);

    public_key: Ed25519.PublicKey,
    sync_port: u16,

    pub fn from_buf(buf: []const u8) error{InvalidDiscoveryPacket}!Packet {
        if (buf.len != SIZE) {
            return error.InvalidDiscoveryPacket;
        }
        if (!std.mem.eql(u8, buf[0..MAGIC_BYTES.len], &MAGIC_BYTES)) {
            return error.InvalidDiscoveryPacket;
        }
        const public_key_end = MAGIC_BYTES.len + Ed25519.PublicKey.encoded_length;
        return .{
            .public_key = Ed25519.PublicKey.fromBytes(
                buf[MAGIC_BYTES.len..public_key_end].*,
            ) catch return error.InvalidDiscoveryPacket,
            .sync_port = std.mem.readInt(u16, buf[public_key_end..SIZE], .big),
        };
    }

    pub fn to_buf(self: Packet) [SIZE]u8 {
        var buf: [SIZE]u8 = undefined;
        {
            var our_writer = Io.Writer.fixed(&buf);
            our_writer.writeAll(&MAGIC_BYTES) catch unreachable;
            our_writer.writeAll(&self.public_key.toBytes()) catch unreachable;
            our_writer.writeInt(u16, self.sync_port, .big) catch unreachable;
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
        listen: *const fn (b: *Listener, io: Io) Error!void,
        shutdown: *const fn (b: *Listener, io: Io) void,
        active_peers: *const fn (b: *Listener, allocator: std.mem.Allocator, io: Io) Error![]const *const Peer,
    };
    vtable: *const VTable,

    pub fn listen(self: *Listener, io: Io) Error!void {
        return self.vtable.listen(self, io);
    }

    pub fn shutdown(self: *Listener, io: Io) void {
        return self.vtable.shutdown(self, io);
    }

    pub fn active_peers(self: *Listener, allocator: std.mem.Allocator, io: Io) Error![]const *const Peer {
        return self.vtable.active_peers(self, allocator, io);
    }
};

pub const Peer = struct {
    pub const VTable = struct {
        dial: *const fn (p: *const Peer, allocator: std.mem.Allocator, io: Io) Error!*Stream,
    };
    vtable: *const VTable,

    public_key: Ed25519.PublicKey,

    pub fn dial(self: *const Peer, allocator: std.mem.Allocator, io: Io) Error!*Stream {
        return self.vtable.dial(self, allocator, io);
    }
};

pub const Stream = struct {
    pub const VTable = struct {
        close: *const fn (s: *Stream, io: Io) void,
    };
    vtable: *const VTable,

    reader: *Io.Reader,
    writer: *Io.Writer,

    pub fn close(self: *Stream, io: Io) void {
        self.vtable.close(self, io);
    }
};

allocator: std.mem.Allocator,
broadcasters: []const *Broadcaster,
config: Config,
fut_broadcaster_loop: Io.Future(void),
io: Io,
listeners: []const *Listener,
profile: Profile,

pub fn init(
    allocator: std.mem.Allocator,
    io: Io,
    config: Config,
    profile: Profile,
    broadcasters: []const *Broadcaster,
    listeners: []const *Listener,
) Error!*Discovery {
    const self = try allocator.create(Discovery);
    errdefer allocator.destroy(self);

    self.* = .{
        .allocator = allocator,
        .broadcasters = broadcasters,
        .config = config,
        .io = io,
        .fut_broadcaster_loop = undefined,
        .listeners = listeners,
        .profile = profile,
    };

    self.fut_broadcaster_loop = try io.concurrent(broadcaster_loop, .{self});
    errdefer self.fut_broadcaster_loop.cancel(io);

    {
        var i: usize = 0;
        errdefer {
            for (self.listeners[0..i]) |listener| {
                listener.shutdown(io);
            }
        }
        for (self.listeners) |listener| {
            try listener.listen(io);
            i += 1;
        }
    }

    return self;
}

pub fn deinit(self: *Discovery) void {
    for (self.listeners) |listener| {
        listener.shutdown(self.io);
    }
    self.fut_broadcaster_loop.cancel(self.io);
    self.allocator.destroy(self);
}

fn broadcaster_loop(self: *Discovery) void {
    while (true) {
        for (self.broadcasters) |broadcaster| {
            broadcaster.broadcast(self.io) catch |err| {
                std.log.err("Failed to broadcast: {}", .{err});
            };
        }
        Io.sleep(self.io, .fromSeconds(5), .awake) catch break;
    }
}

pub fn peers(
    self: *const Discovery,
    allocator: std.mem.Allocator,
) Error![]const *const Peer {
    var peers_array = std.ArrayList(*const Peer).empty;
    errdefer peers_array.deinit(allocator);
    for (self.listeners) |listener| {
        const listener_peers = try listener.active_peers(allocator, self.io);
        defer allocator.free(listener_peers);
        try peers_array.appendSlice(allocator, listener_peers);
    }
    return peers_array.toOwnedSlice(allocator);
}
