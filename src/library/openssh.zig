const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;

const KEY_TYPE = "ssh-ed25519";
const MAGIC = "openssh-key-v1\x00";
const PRIVATE_KEY_FOOTER = "-----END OPENSSH PRIVATE KEY-----";
const PRIVATE_KEY_HEADER = "-----BEGIN OPENSSH PRIVATE KEY-----";

pub const ParseError = error{
    EncryptedPrivateKey,
    InvalidKeyFormat,
    UnsupportedKeyType,
};

pub fn parse_private_key(contents: []const u8) ParseError!Ed25519.KeyPair {
    if (!std.mem.startsWith(u8, contents, PRIVATE_KEY_HEADER)) return error.InvalidKeyFormat;
    const body = contents[PRIVATE_KEY_HEADER.len..];
    const footer_start = std.mem.find(u8, body, PRIVATE_KEY_FOOTER) orelse {
        return error.InvalidKeyFormat;
    };

    var decoded_buf: [8192]u8 = undefined;
    const decoder = std.base64.standard.decoderWithIgnore("\r\n");
    const decoded_len = decoder.decode(&decoded_buf, body[0..footer_start]) catch {
        return error.InvalidKeyFormat;
    };

    var reader = Io.Reader.fixed(decoded_buf[0..decoded_len]);
    return parse_envelope(&reader) catch |err| switch (err) {
        error.EndOfStream, error.ReadFailed => error.InvalidKeyFormat,
        else => |e| e,
    };
}

pub fn write_private_key(io: Io, writer: *Io.Writer, key_pair: Ed25519.KeyPair) Io.Writer.Error!void {
    var public_buf: [64]u8 = undefined;
    var public_writer = Io.Writer.fixed(&public_buf);
    try write_string(&public_writer, KEY_TYPE);
    try write_string(&public_writer, &key_pair.public_key.toBytes());

    var check: [4]u8 = undefined;
    io.random(&check);

    var private_buf: [256]u8 = undefined;
    var private_writer = Io.Writer.fixed(&private_buf);
    try private_writer.writeAll(&check);
    try private_writer.writeAll(&check);
    try private_writer.writeAll(public_writer.buffered());
    try write_string(&private_writer, &key_pair.secret_key.toBytes());
    try write_string(&private_writer, "");
    var padding: u8 = 1;
    while (private_writer.end % 8 != 0) : (padding += 1) {
        try private_writer.writeByte(padding);
    }

    var envelope_buf: [512]u8 = undefined;
    var envelope_writer = Io.Writer.fixed(&envelope_buf);
    try envelope_writer.writeAll(MAGIC);
    try write_string(&envelope_writer, "none");
    try write_string(&envelope_writer, "none");
    try write_string(&envelope_writer, "");
    try envelope_writer.writeInt(u32, 1, .big);
    try write_string(&envelope_writer, public_writer.buffered());
    try write_string(&envelope_writer, private_writer.buffered());

    var encoded_buf: [1024]u8 = undefined;
    var encoded = std.base64.standard.Encoder.encode(&encoded_buf, envelope_writer.buffered());

    try writer.writeAll(PRIVATE_KEY_HEADER ++ "\n");
    while (encoded.len > 0) {
        const line_len = @min(encoded.len, 70);
        try writer.print("{s}\n", .{encoded[0..line_len]});
        encoded = encoded[line_len..];
    }
    try writer.writeAll(PRIVATE_KEY_FOOTER ++ "\n");
}

fn parse_envelope(reader: *Io.Reader) (ParseError || Io.Reader.Error)!Ed25519.KeyPair {
    if (!std.mem.eql(u8, try reader.take(MAGIC.len), MAGIC)) return error.InvalidKeyFormat;

    const cipher_name = try take_string(reader);
    _ = try take_string(reader);
    _ = try take_string(reader);
    if (!std.mem.eql(u8, cipher_name, "none")) return error.EncryptedPrivateKey;

    if (try reader.takeInt(u32, .big) != 1) return error.InvalidKeyFormat;
    _ = try take_string(reader);

    var private_reader = Io.Reader.fixed(try take_string(reader));
    return try parse_private_section(&private_reader);
}

fn parse_private_section(reader: *Io.Reader) (ParseError || Io.Reader.Error)!Ed25519.KeyPair {
    const first_check = try reader.takeInt(u32, .big);
    const second_check = try reader.takeInt(u32, .big);
    if (first_check != second_check) return error.InvalidKeyFormat;

    if (!std.mem.eql(u8, try take_string(reader), KEY_TYPE)) return error.UnsupportedKeyType;

    const public_key = try take_string(reader);
    const secret_key = try take_string(reader);
    if (secret_key.len != Ed25519.SecretKey.encoded_length) return error.InvalidKeyFormat;

    const key_pair = Ed25519.KeyPair.generateDeterministic(
        secret_key[0..Ed25519.KeyPair.seed_length].*,
    ) catch return error.InvalidKeyFormat;
    if (!std.mem.eql(u8, &key_pair.secret_key.toBytes(), secret_key)) return error.InvalidKeyFormat;
    if (!std.mem.eql(u8, &key_pair.public_key.toBytes(), public_key)) return error.InvalidKeyFormat;
    return key_pair;
}

fn take_string(reader: *Io.Reader) Io.Reader.Error![]u8 {
    return try reader.take(try reader.takeInt(u32, .big));
}

fn write_string(writer: *Io.Writer, string: []const u8) Io.Writer.Error!void {
    try writer.writeInt(u32, @intCast(string.len), .big);
    try writer.writeAll(string);
}

// ===== //
// Tests //
// ===== //

const TEST_PRIVATE_KEY =
    \\-----BEGIN OPENSSH PRIVATE KEY-----
    \\b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    \\QyNTUxOQAAACAQdcfwWzqEcQYnZmIRjaPHTkaWu6pZz38BBSw8YjBKAwAAAJDU7SXz1O0l
    \\8wAAAAtzc2gtZWQyNTUxOQAAACAQdcfwWzqEcQYnZmIRjaPHTkaWu6pZz38BBSw8YjBKAw
    \\AAAEDEP4U0xpWyIHmEPumsPJpfY/vZ8i4C+6E8K+glEqtqYRB1x/BbOoRxBidmYhGNo8dO
    \\Rpa7qlnPfwEFLDxiMEoDAAAADWJlZWxkaW5nLXRlc3Q=
    \\-----END OPENSSH PRIVATE KEY-----
    \\
;

test "parse_private_key loads a key from ssh-keygen" {
    const key_pair = try parse_private_key(TEST_PRIVATE_KEY);

    var wire: [51]u8 = undefined;
    try std.base64.standard.Decoder.decode(
        &wire,
        "AAAAC3NzaC1lZDI1NTE5AAAAIBB1x/BbOoRxBidmYhGNo8dORpa7qlnPfwEFLDxiMEoD",
    );
    try std.testing.expectEqualSlices(u8, wire[19..], &key_pair.public_key.toBytes());
}

test "parse_private_key accepts CRLF line endings" {
    const allocator = std.testing.allocator;
    const contents = try std.mem.replaceOwned(u8, allocator, TEST_PRIVATE_KEY, "\n", "\r\n");
    defer allocator.free(contents);

    const expected = try parse_private_key(TEST_PRIVATE_KEY);
    const actual = try parse_private_key(contents);
    try std.testing.expectEqualSlices(u8, &expected.secret_key.toBytes(), &actual.secret_key.toBytes());
}

test "parse_private_key rejects passphrase-protected keys" {
    try std.testing.expectError(ParseError.EncryptedPrivateKey, parse_private_key(
        \\-----BEGIN OPENSSH PRIVATE KEY-----
        \\b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABCBY00o6r
        \\tq102QU7SwXFQ0AAAAIAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAINyQYx+0CjK0v8LJ
        \\SBs9+0xU3c5/zRBSY4AiQ1y7VKlfAAAAkBeK9mvmkoaHk8xmWrCzRhLV8sfwUoUoLXwHLs
        \\PRDdPla4QCHn93vew9Klx2osEkD/d471TuqEMdSPclUa1xDvLz/kw0mvuxDGWt3/chK99g
        \\hS8OiuN6pKBP2Fu8ODchj3vxnOF2tW0PmljMpkRNnpD7VM0khRMrGy9ptT27kic/o1Pif5
        \\2MDeB4IoPiSA3vcA==
        \\-----END OPENSSH PRIVATE KEY-----
        \\
    ));
}

test "parse_private_key rejects keys which aren't Ed25519" {
    try std.testing.expectError(ParseError.UnsupportedKeyType, parse_private_key(
        \\-----BEGIN OPENSSH PRIVATE KEY-----
        \\b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS
        \\1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQQH+zlyStQdue1m5DRWOEldXUP49h0I
        \\NHXf9+xHDfhiYzvS8wAWJse8eMXjbJPtvslDFzAxL+bLUAacHDWMPqAvAAAAqLfxG4W38R
        \\uFAAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBAf7OXJK1B257Wbk
        \\NFY4SV1dQ/j2HQg0dd/37EcN+GJjO9LzABYmx7x4xeNsk+2+yUMXMDEv5stQBpwcNYw+oC
        \\8AAAAhAO6W2MYfRFAqtYXKLhZCiT5mqyriBTHKKcGFtqVr4AXBAAAADWJlZWxkaW5nLXRl
        \\c3QBAg==
        \\-----END OPENSSH PRIVATE KEY-----
        \\
    ));
}

test "parse_private_key rejects contents which aren't an OpenSSH private key" {
    const raw_key: [Ed25519.SecretKey.encoded_length]u8 = @splat(0);
    for ([_][]const u8{
        "",
        "junk",
        &raw_key,
        PRIVATE_KEY_HEADER,
        PRIVATE_KEY_HEADER ++ "\n" ++ PRIVATE_KEY_FOOTER,
        PRIVATE_KEY_HEADER ++ "\n!!!!\n" ++ PRIVATE_KEY_FOOTER,
    }) |contents| {
        try std.testing.expectError(ParseError.InvalidKeyFormat, parse_private_key(contents));
    }
}

test "parse_private_key rejects a body truncated at any point" {
    const footer_start = std.mem.find(u8, TEST_PRIVATE_KEY, PRIVATE_KEY_FOOTER).?;
    var buf: [TEST_PRIVATE_KEY.len]u8 = undefined;
    for (PRIVATE_KEY_HEADER.len..footer_start - 1) |end| {
        const contents = try std.fmt.bufPrint(&buf, "{s}{s}", .{ TEST_PRIVATE_KEY[0..end], PRIVATE_KEY_FOOTER });
        try std.testing.expectError(ParseError.InvalidKeyFormat, parse_private_key(contents));
    }
}

test "parse_private_key rejects a public key which doesn't match its private key" {
    var key_pair = Ed25519.KeyPair.generate(std.testing.io);
    key_pair.public_key = Ed25519.KeyPair.generate(std.testing.io).public_key;

    var buf: [1024]u8 = undefined;
    var writer = Io.Writer.fixed(&buf);
    try write_private_key(std.testing.io, &writer, key_pair);
    try std.testing.expectError(ParseError.InvalidKeyFormat, parse_private_key(writer.buffered()));
}

test "write_private_key round trips through parse_private_key" {
    const expected = Ed25519.KeyPair.generate(std.testing.io);

    var buf: [1024]u8 = undefined;
    var writer = Io.Writer.fixed(&buf);
    try write_private_key(std.testing.io, &writer, expected);

    const actual = try parse_private_key(writer.buffered());
    try std.testing.expectEqualSlices(u8, &expected.secret_key.toBytes(), &actual.secret_key.toBytes());
    try std.testing.expectEqualSlices(u8, &expected.public_key.toBytes(), &actual.public_key.toBytes());
}
