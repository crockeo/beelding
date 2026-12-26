const UnixTransport = @This();

const std = @import("std");
const Io = std.Io;

const StreamConnection = @import("StreamConnection.zig");
const Transport = @import("../../interfaces/Transport.zig");

pub const DEFAULT_PATH = "/run/beelding/beelding.sock";

address: Io.net.UnixAddress,
interface: Transport,
server: ?Io.net.Server,

pub fn init_client(path: []const u8) !UnixTransport {
    return init(.dial, try .init(path), null);
}

pub fn init_server(io: Io, path: []const u8) !UnixTransport {
    const address = try Io.net.UnixAddress.init(path);
    return init(.listen, address, try listen(io, address));
}

fn init(direction: Transport.Direction, address: Io.net.UnixAddress, server: ?Io.net.Server) UnixTransport {
    return .{
        .address = address,
        .interface = .{
            .direction = direction,
            .id = "beelding/unix/1",
            .vtable = &.{
                .params = &params,
                .dial = &dial,
                .accept = &accept,
            },
        },
        .server = server,
    };
}

pub fn deinit(self: *UnixTransport, io: Io) void {
    if (self.server) |*server| {
        server.deinit(io);
        Io.Dir.cwd().deleteFile(io, self.address.path) catch |err| {
            std.log.warn("Failed to remove the socket at {s}: {}", .{ self.address.path, err });
        };
    }
}

fn listen(io: Io, address: Io.net.UnixAddress) !Io.net.Server {
    return address.listen(io, .{}) catch |err| {
        if (err != error.AddressInUse or !try is_abandoned(io, address)) {
            return err;
        }
        try Io.Dir.cwd().deleteFile(io, address.path);
        return try address.listen(io, .{});
    };
}

fn is_abandoned(io: Io, address: Io.net.UnixAddress) !bool {
    const stat = try Io.Dir.cwd().statFile(io, address.path, .{ .follow_symlinks = false });
    if (stat.kind != .unix_domain_socket) {
        return false;
    }
    const stream = address.connect(io) catch |err| {
        if (err == error.ConnectionRefused) {
            return true;
        }
        return err;
    };
    stream.close(io);
    return false;
}

fn params(t: *Transport) ?[]const u8 {
    _ = t;
    return null;
}

fn dial(
    t: *Transport,
    allocator: std.mem.Allocator,
    io: Io,
    peer: ?Transport.Peer,
) Transport.Error!*Transport.Connection {
    _ = peer;
    const self: *UnixTransport = @fieldParentPtr("interface", t);

    const connection = try allocator.create(StreamConnection);
    errdefer allocator.destroy(connection);
    connection.open(allocator, io, try self.address.connect(io));
    return &connection.interface;
}

fn accept(t: *Transport, allocator: std.mem.Allocator, io: Io) Transport.Error!*Transport.Connection {
    const self: *UnixTransport = @fieldParentPtr("interface", t);
    const server = if (self.server) |*server| server else return error.NotListening;

    const connection = try allocator.create(StreamConnection);
    errdefer allocator.destroy(connection);
    connection.open(allocator, io, try server.accept(io));
    return &connection.interface;
}
