const EncryptedChannel = @This();

const std = @import("std");
const Io = std.Io;

const keys = @import("keys.zig");

inner_reader: *Io.Reader,
inner_writer: *Io.Writer,

reader: Io.Reader,
writer: Io.Writer,

pub fn init(
    reader: *Io.Reader,
    writer: *Io.Writer,
    shared_secret: [keys.Transmission.EncapsulatedSecret.shared_length]u8,
) EncryptedChannel {
    _ = reader;
    _ = writer;
    _ = shared_secret;
    @panic("TODO");
}
