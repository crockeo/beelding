const std = @import("std");

const keys = @import("keys.zig");
const TrustStore = @import("TrustStore.zig");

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
