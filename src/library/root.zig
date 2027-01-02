const std = @import("std");

const keys = @import("keys.zig");

/// A list of trusted devices signed by a user.
/// The user may be the owner of the device,
/// or it may be a peer that the owner trusts.
pub const TrustedDevices = struct {
    devices: []const keys.Device.PublicKey,
    version: u16,
    devices_signature: keys.User.Signature,
};

/// Another user that the owner of the device trusts.
pub const TrustedPeer = struct {
    /// The key of the peer that we trust.
    public_key: keys.User.PublicKey,

    /// The devices that the peer has told us belong to them.
    /// This list is signed by the peer's secret key.
    trusted_devices: ?TrustedDevices,
};

/// A collection of peers that the owner of this device trusts.
pub const TrustedPeers = struct {
    peers: []const TrustedPeer,
    version: u16,

    /// The signature of the public keys of the trusted peers.
    /// Note that this does not also sign the trusted devices list,
    /// as each `TrustedDevices` is signed by the secret key of the peer we trust.
    signature: keys.User.Signature,
};

/// The common subset of fields that are shared by both
/// interactive and non-interactive nodes.
pub const TrustStore = struct {
    /// The key of the current device.
    device_key: keys.Device.KeyPair,

    /// The public key of the user which owns this device.
    user_key: keys.User.PublicKey,

    /// The list of our devices, which we trust.
    /// This is signed by our secret key.
    trusted_devices: ?TrustedDevices,

    /// The list of peers that we trust.
    /// Each peer is signed by our secret key.
    /// Their device list is signed by their secret key.
    trusted_peers: ?TrustedPeers,
};

/// A complete instance of beelding, including all of the components it needs to function.
pub const Node = struct {
    trust_store: TrustStore,
};

/// A version of `Node` which is run in an interactive environment,
/// like a computer hooked up to an input device or a phone.
pub const InteractiveNode = struct {
    node: Node,
    user_encrypted: keys.UserEncrypted,
};
