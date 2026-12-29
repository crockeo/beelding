const std = @import("std");

pub const Device = std.crypto.sign.Ed25519;
pub const Space = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
pub const User = std.crypto.sign.mldsa.MLDSA65;
