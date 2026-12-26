const UUID = @This();

const std = @import("std");
const Io = std.Io;

pub const SIZE = @sizeOf(u128);

value: u128,

pub fn new(value: u128) UUID {
    return .{ .value = value };
}

pub fn v7(io: Io) UUID {
    var bytes: [16]u8 = undefined;

    // 48bit -> millisecond timestamp
    {
        const time: u48 = @intCast(std.Io.Clock.real.now(io).toMilliseconds() & 0xFFFFFFFFFFFF);
        std.mem.writeInt(u48, bytes[0..6], time, .big);
    }

    // 4bit -> version (0b0111)
    bytes[6] = 0;
    bytes[6] |= 0b01110000;

    // 12bit -> random
    {
        var buf: [2]u8 = undefined;
        std.Io.random(io, &buf);
        buf[0] &= 0b00001111;
        bytes[6] |= buf[0];
        bytes[7] = buf[1];
    }

    // 2bit -> var
    bytes[8] = 0;
    bytes[8] |= 0b10000000;

    // 62bit -> random
    {
        var buf: [8]u8 = undefined;
        std.Io.random(io, &buf);
        buf[0] &= 0b00111111;
        bytes[8] |= buf[0];
        std.mem.copyForwards(u8, bytes[9..], buf[1..]);
    }

    return .{ .value = std.mem.readInt(u128, &bytes, .big) };
}

pub fn as_bytes(self: UUID) [16]u8 {
    var buf: [16]u8 = undefined;
    std.mem.writeInt(u128, &buf, self.value, .big);
    return buf;
}

pub fn as_string(self: UUID) [36]u8 {
    var buf: [36]u8 = undefined;
    var writer = Io.Writer.fixed(&buf);

    const bytes = self.as_bytes();
    writer.print("{x}", .{bytes[0..4]}) catch unreachable;
    writer.writeAll("-") catch unreachable;
    writer.print("{x}", .{bytes[4..6]}) catch unreachable;
    writer.writeAll("-") catch unreachable;
    writer.print("{x}", .{bytes[6..8]}) catch unreachable;
    writer.writeAll("-") catch unreachable;
    writer.print("{x}", .{bytes[8..10]}) catch unreachable;
    writer.writeAll("-") catch unreachable;
    writer.print("{x}", .{bytes[10..16]}) catch unreachable;

    return buf;
}

test "UUID -- as_string" {
    const bytes = [16]u8{ 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff };
    const uuid = UUID.from_bytes(bytes);
    try std.testing.expectEqualSlices(
        u8,
        "00112233-4455-6677-8899-aabbccddeeff",
        &uuid.as_string(),
    );
}

pub fn from_bytes(bytes: [16]u8) UUID {
    return .{
        .value = std.mem.readInt(u128, &bytes, .big),
    };
}

pub fn from_string(string: []const u8) error{ParseError}!UUID {
    if (string.len != 36) {
        return error.ParseError;
    }
    if (string[8] != '-' or
        string[13] != '-' or
        string[18] != '-' or
        string[23] != '-')
    {
        return error.ParseError;
    }

    var bytes: [16]u8 = undefined;
    var i: usize = 0;
    for ([_][]const u8{
        string[0..8],
        string[9..13],
        string[14..18],
        string[19..23],
        string[24..36],
    }) |segment| {
        var segment_i: usize = 0;
        while (segment_i < segment.len) : (segment_i += 2) {
            bytes[i] = std.fmt.parseInt(u8, segment[segment_i .. segment_i + 2], 16) catch return error.ParseError;
            i += 1;
        }
    }

    return from_bytes(bytes);
}

test "UUID -- from_string" {
    const uuid = try UUID.from_string("00112233-4455-6677-8899-aabbccddeeff");
    const expected_bytes = [16]u8{ 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff };
    try std.testing.expectEqual(UUID.from_bytes(expected_bytes), uuid);
}

pub fn eql(self: UUID, other: UUID) bool {
    return self.value == other.value;
}

pub fn jsonStringify(self: UUID, jws: anytype) error{WriteFailed}!void {
    var buf: [32]u8 = undefined;
    _ = std.fmt.bufPrint(&buf, "{x:0>32}", .{self.value}) catch unreachable;
    try jws.write(&buf);
}

pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !UUID {
    const str = try std.json.innerParse([]const u8, allocator, source, options);
    const value = try std.fmt.parseInt(u128, str, 16);
    return UUID.new(value);
}
