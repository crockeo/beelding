const TcpTransport = @This();

const std = @import("std");
const Io = std.Io;

const Transport = @import("../../interfaces/Transport.zig");

const BUFFER_SIZE = 8192;
const ID = "beelding/tcp/1";
const MAX_PORT_WIDTH = 5;

interface: Transport,
port_buffer: [MAX_PORT_WIDTH]u8,
port_width: usize,
server: Io.net.Server,

pub fn init(io: Io, address: Io.net.IpAddress) !TcpTransport {
    const server = try address.listen(io, .{ .mode = .stream, .protocol = .tcp });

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

    const connection = try allocator.create(Connection);
    errdefer allocator.destroy(connection);
    connection.open(allocator, io, try address.connect(io, .{ .mode = .stream, .protocol = .tcp }));
    return &connection.interface;
}

fn accept(t: *Transport, allocator: std.mem.Allocator, io: Io) Transport.Error!*Transport.Connection {
    const self: *TcpTransport = @fieldParentPtr("interface", t);

    const connection = try allocator.create(Connection);
    errdefer allocator.destroy(connection);
    connection.open(allocator, io, try self.server.accept(io));
    return &connection.interface;
}

const Connection = struct {
    allocator: std.mem.Allocator,
    interface: Transport.Connection,
    read_buffer: [BUFFER_SIZE]u8,
    reader: Io.net.Stream.Reader,
    stream: Io.net.Stream,
    write_buffer: [BUFFER_SIZE]u8,
    writer: Io.net.Stream.Writer,

    fn open(self: *Connection, allocator: std.mem.Allocator, io: Io, stream: Io.net.Stream) void {
        self.allocator = allocator;
        self.stream = stream;
        self.reader = stream.reader(io, &self.read_buffer);
        self.writer = stream.writer(io, &self.write_buffer);
        self.interface = .{
            .vtable = &.{ .close = &close },
            .reader = &self.reader.interface,
            .writer = &self.writer.interface,
        };
    }

    fn close(c: *Transport.Connection, io: Io) void {
        const self: *Connection = @fieldParentPtr("interface", c);
        self.stream.close(io);
        self.allocator.destroy(self);
    }
};
