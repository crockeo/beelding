const TcpTransport = @This();

const std = @import("std");
const Io = std.Io;

const StreamConnection = @import("StreamConnection.zig");
const Transport = @import("../../interfaces/Transport.zig");

const ID = "beelding/tcp/1";
const MAX_PORT_WIDTH = 5;

interface: Transport,
port_buffer: [MAX_PORT_WIDTH]u8,
port_width: usize,
server: Io.net.Server,

pub fn init(io: Io, address: Io.net.IpAddress) !TcpTransport {
    const server = try address.listen(io, .{ .mode = .stream, .protocol = .tcp, .reuse_address = true });

    var port_buffer: [MAX_PORT_WIDTH]u8 = undefined;
    const port = std.fmt.bufPrint(&port_buffer, "{d}", .{server.socket.address.getPort()}) catch unreachable;
    return .{
        .interface = .{
            .direction = .both,
            .id = ID,
            .vtable = &.{
                .params = &params,
                .dial = &dial,
                .accept = &accept,
            },
        },
        .port_buffer = port_buffer,
        .port_width = port.len,
        .server = server,
    };
}

pub fn deinit(self: *TcpTransport, io: Io) void {
    self.server.deinit(io);
}

fn params(t: *Transport) ?[]const u8 {
    const self: *TcpTransport = @fieldParentPtr("interface", t);
    return self.port_buffer[0..self.port_width];
}

fn dial(
    t: *Transport,
    allocator: std.mem.Allocator,
    io: Io,
    peer: ?Transport.Peer,
) Transport.Error!*Transport.Connection {
    _ = t;
    const known = peer orelse return error.UnknownPeer;
    var address = known.source orelse return error.UnknownAddress;
    address.setPort(try std.fmt.parseInt(u16, known.params, 10));

    const connection = try allocator.create(StreamConnection);
    errdefer allocator.destroy(connection);
    connection.open(allocator, io, try address.connect(io, .{ .mode = .stream, .protocol = .tcp }));
    return &connection.interface;
}

fn accept(t: *Transport, allocator: std.mem.Allocator, io: Io) Transport.Error!*Transport.Connection {
    const self: *TcpTransport = @fieldParentPtr("interface", t);

    const connection = try allocator.create(StreamConnection);
    errdefer allocator.destroy(connection);
    connection.open(allocator, io, try self.server.accept(io));
    return &connection.interface;
}
