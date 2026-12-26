const StreamConnection = @This();

const std = @import("std");
const Io = std.Io;

const Transport = @import("../../interfaces/Transport.zig");

allocator: std.mem.Allocator,
interface: Transport.Connection,
read_buffer: [8192]u8,
reader: Io.net.Stream.Reader,
stream: Io.net.Stream,
write_buffer: [8192]u8,
writer: Io.net.Stream.Writer,

pub fn open(self: *StreamConnection, allocator: std.mem.Allocator, io: Io, stream: Io.net.Stream) void {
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
    const self: *StreamConnection = @fieldParentPtr("interface", c);
    self.stream.close(io);
    self.allocator.destroy(self);
}
