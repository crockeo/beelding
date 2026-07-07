const Self = @This();

const std = @import("std");
const Io = std.Io;

const READER_VTABLE = Io.Reader.VTable{ .stream = stream };
const WRITER_VTABLE = Io.Writer.VTable{
    .drain = drain,
    .flush = Io.Writer.noopFlush,
};

buffer: []u8,
closed: bool,
io: Io,
mutex: Io.Mutex,
reader: Io.Reader,
reader_cond: Io.Condition,
writer: Io.Writer,
writer_cond: Io.Condition,
writer_head: usize,

pub fn init(io: Io, buffer: []u8) Self {
    const read_buf_len = @divFloor(buffer.len, 4);
    return .{
        .buffer = buffer[read_buf_len..],
        .closed = false,
        .io = io,
        .mutex = .init,
        .reader = .{
            .buffer = buffer[0..read_buf_len],
            .end = 0,
            .seek = 0,
            .vtable = &READER_VTABLE,
        },
        .reader_cond = .init,
        .writer = .{
            .buffer = &.{},
            .vtable = &WRITER_VTABLE,
        },
        .writer_cond = .init,
        .writer_head = 0,
    };
}

pub fn close(self: *Self, io: Io) !void {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    self.closed = true;
    self.reader_cond.broadcast(io);
}

fn drain(
    self_raw: *Io.Writer,
    data: []const []const u8,
    splat: usize,
) Io.Writer.Error!usize {
    const self: *Self = @fieldParentPtr("writer", self_raw);

    self.mutex.lock(self.io) catch return Io.Writer.Error.WriteFailed;
    defer self.mutex.unlock(self.io);
    if (self.closed) {
        return Io.Writer.Error.WriteFailed;
    }

    while (self.writer_head == self.buffer.len) {
        self.writer_cond.wait(self.io, &self.mutex) catch return Io.Writer.Error.WriteFailed;
    }

    var total_written: usize = 0;
    for (data[0 .. data.len - 1]) |slice| {
        total_written += self.write_slice(slice);
    }
    for (0..splat) |_| {
        total_written += self.write_slice(data[data.len - 1]);
    }

    self.reader_cond.signal(self.io);
    return total_written;
}

fn write_slice(self: *Self, slice: []const u8) usize {
    const to_write = @min(slice.len, self.buffer.len - self.writer_head);
    @memmove(
        self.buffer[self.writer_head .. self.writer_head + to_write],
        slice[0..to_write],
    );
    self.writer_head += to_write;
    return to_write;
}

fn stream(
    self_raw: *Io.Reader,
    writer: *Io.Writer,
    limit: Io.Limit,
) Io.Reader.StreamError!usize {
    if (limit == .nothing) {
        return 0;
    }
    const self: *Self = @fieldParentPtr("reader", self_raw);

    self.mutex.lock(self.io) catch return Io.Reader.StreamError.ReadFailed;
    defer self.mutex.unlock(self.io);
    while (self.writer_head == 0) {
        if (self.closed) {
            return Io.Reader.StreamError.EndOfStream;
        }
        self.reader_cond.wait(self.io, &self.mutex) catch return Io.Reader.StreamError.ReadFailed;
    }

    const to_stream = @min(self.writer_head, @intFromEnum(limit));
    const written = try writer.write(self.buffer[0..to_stream]);
    @memmove(
        self.buffer[0 .. self.writer_head - written],
        self.buffer[written..self.writer_head],
    );
    self.writer_head -= written;
    self.writer_cond.signal(self.io);
    return to_stream;
}

test "Buffer -- write" {
    var buf: [16]u8 = undefined;
    var buffer = Self.init(std.testing.io, &buf);

    _ = try buffer.writer.writeAll("hello world");
    try buffer.close(std.testing.io);

    var output: [16]u8 = undefined;
    const output_len = try buffer.reader.readSliceShort(&output);

    try std.testing.expectEqualSlices(u8, "hello world", output[0..output_len]);
}

test "Buffer -- write random data" {
    const Test = struct {
        const ThisTest = @This();

        reader_error: ?anyerror = null,
        writer_error: ?anyerror = null,

        fn reader_main(ctx: *ThisTest, buffer: *Self, input: []const u8) !void {
            ThisTest.reader_main_internal(buffer, input) catch |err| {
                ctx.reader_error = err;
            };
        }

        fn reader_main_internal(buffer: *Self, input: []const u8) !void {
            var buf: [16]u8 = undefined;
            var read: usize = 0;
            while (read < input.len) {
                const segment_len = try buffer.reader.readSliceShort(&buf);
                try std.testing.expectEqualSlices(
                    u8,
                    input[read .. read + segment_len],
                    buf[0..segment_len],
                );
                read += segment_len;
            }
        }

        fn writer_main(ctx: *ThisTest, buffer: *Self, input: []const u8) !void {
            buffer.writer.writeAll(input) catch |err| {
                ctx.writer_error = err;
            };
            try buffer.close(std.testing.io);
        }
    };

    var ctx = Test{};

    var buf: [64]u8 = undefined;
    var buffer = Self.init(std.testing.io, &buf);

    const input = "this is a bunch of random text that i have decided to type in order to fill out this buffer with a bunch of data. the idea is that i will be doing this to see if there is an error in the Buffer implementation when i push more data through it than it has in its buffers.";
    const reader_handle = try std.Thread.spawn(
        .{ .allocator = std.testing.allocator },
        Test.reader_main,
        .{ &ctx, &buffer, input },
    );
    const writer_handle = try std.Thread.spawn(
        .{ .allocator = std.testing.allocator },
        Test.writer_main,
        .{ &ctx, &buffer, input },
    );

    reader_handle.join();
    writer_handle.join();
}
