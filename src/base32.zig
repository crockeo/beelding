const std = @import("std");

const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

fn reverse_alphabet(c: u8) u8 {
    if (c >= 'A' and c <= 'Z') {
        return c - 'A';
    }
    if (c >= '2' and c <= '7') {
        return (c - '2') + 26;
    }
    unreachable;
}

/// Converts from a byte string --> base32.
///
/// Assumes that `dst` has the required capacity to encode src.
///
/// Returns the slice of `dst` which points to the converted bytes.
pub fn encode(dst: []u8, src: []const u8) []const u8 {
    var i: usize = 0;
    while (true) : (i += 1) {
        if (i * 5 >= src.len) {
            break;
        }
        const src_segment = src[i * 5 .. @min((i + 1) * 5, src.len)];

        var chunk = std.mem.zeroes([5]u8);
        @memcpy(chunk[0..src_segment.len], src_segment);

        var chunk_bytes: u40 = 0;
        for (chunk) |chunk_byte| {
            chunk_bytes = (chunk_bytes << 8) | chunk_byte;
        }

        inline for (0..8) |j| {
            if (j * 5 > src_segment.len * 8) {
                dst[i * 8 + j] = '=';
            } else {
                const shift_width = (7 - j) * 5;
                const value = (chunk_bytes & (0b11111 << shift_width)) >> shift_width;
                const char = ALPHABET[value];
                dst[i * 8 + j] = char;
            }
        }
    }
    return dst[0 .. i * 8];
}

/// Returns the number of bytes required to represent `src` as base32.
pub fn encoded_len(src_len: usize) usize {
    var ret = src_len / 5;
    if (src_len % 5 != 0) {
        ret += 1;
    }
    return ret * 8;
}

/// Converts from base32 --> a byte string.
///
/// Assumes that `dst` has the required capacity to encode src.
/// Assumes that `src` is valid base32.
///
/// Returns the slice of `dst` which points to the converted bytes.
pub fn decode(dst: []u8, src: []const u8) []const u8 {
    var dst_len: usize = 0;
    for (0..src.len / 8) |i| {
        const src_segment = src[i * 8 .. @min((i + 1) * 8, src.len)];
        var chunk: u40 = 0;
        var last_byte: ?usize = null;
        for (0.., src_segment) |j, src_segment_byte| {
            if (src_segment_byte == '=') {
                last_byte = j * 5 / 8;
                chunk <<= @intCast(5 * (src_segment.len - j));
                break;
            }
            chunk = (chunk << 5) + reverse_alphabet(src_segment_byte);
        }
        inline for (0..5) |j| {
            if (last_byte == null or j < last_byte.?) {
                const shift_width = (4 - j) * 8;
                const chunk_byte: u8 = @intCast((chunk & (0b11111111 << shift_width)) >> shift_width);
                dst[dst_len] = chunk_byte;
                dst_len += 1;
            }
        }
    }
    return dst[0..dst_len];
}

/// Returns the number of bytes required to represent `src` as a byte string.
///
/// If (src.len % 8) != 0, assume it is the nearest multiple of 8,
/// as `decode` will treat this as additional buffer.
pub fn decoded_len(src_len: usize) usize {
    return ((src_len + src_len % 8) / 8) * 5;
}

test "encode foobar" {
    const src = "foobar";
    var dst = std.mem.zeroes([encoded_len(src.len)]u8);
    try std.testing.expectEqualSlices(
        u8,
        "MZXW6YTBOI======",
        encode(&dst, src),
    );
}

test "decode MZXW6YTBOI======" {
    const src = "MZXW6YTBOI======";
    var dst = std.mem.zeroes([decoded_len(src.len)]u8);
    try std.testing.expectEqualSlices(
        u8,
        "foobar",
        decode(&dst, src),
    );
}

test "round-trip foobar" {
    const src = "foobar";
    var encoded_bytes: [encoded_len(src.len)]u8 = undefined;
    var decoded_bytes: [decoded_len(encoded_bytes.len)]u8 = undefined;

    const encoded = encode(&encoded_bytes, src);
    try std.testing.expectEqualSlices(
        u8,
        "MZXW6YTBOI======",
        encoded,
    );

    const decoded = decode(&decoded_bytes, encoded);
    try std.testing.expectEqualSlices(
        u8,
        "foobar",
        decoded,
    );
}
