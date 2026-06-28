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
    var bits: u4 = 0;
    var buffer: u16 = 0;
    var index: usize = 0;
    for (src) |byte| {
        buffer = (buffer << 8) | byte;
        bits += 8;
        while (bits >= 5) : (index += 1) {
            bits -= 5;
            const value = (buffer >> bits) & 0b11111;
            dst[index] = ALPHABET[value];
        }
    }

    if (bits > 0) {
        const value = (buffer << (5 - bits)) & 0b11111;
        dst[index] = ALPHABET[value];
        index += 1;
    }

    while (index % 8 != 0) : (index += 1) {
        dst[index] = '=';
    }

    return dst[0..index];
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
    var bits: u4 = 0;
    var buffer: u16 = 0;
    var index: usize = 0;
    for (src) |byte| {
        if (byte == '=') {
            break;
        }
        const byte_value = reverse_alphabet(byte);
        buffer = (buffer << 5) | byte_value;
        bits += 5;
        while (bits >= 8) : (index += 1) {
            bits -= 8;
            dst[index] = @intCast((buffer >> bits) & 0b11111111);
        }
    }
    return dst[0..index];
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

test "decode MRSWCZDC" {
    const src = "MRSWCZDC";
    var dst = std.mem.zeroes([decoded_len(src.len)]u8);
    try std.testing.expectEqualSlices(
        u8,
        "deadb",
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

test "round-trip complicated" {
    const src = "this is a longer sentence that i am encoding";
    var encoded_bytes: [encoded_len(src.len)]u8 = undefined;
    var decoded_bytes: [decoded_len(encoded_bytes.len)]u8 = undefined;

    const encoded = encode(&encoded_bytes, src);
    try std.testing.expectEqualSlices(
        u8,
        "ORUGS4ZANFZSAYJANRXW4Z3FOIQHGZLOORSW4Y3FEB2GQYLUEBUSAYLNEBSW4Y3PMRUW4ZY=",
        encoded,
    );

    const decoded = decode(&decoded_bytes, encoded);
    try std.testing.expectEqualSlices(
        u8,
        "this is a longer sentence that i am encoding",
        decoded,
    );
}
