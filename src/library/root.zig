const std = @import("std");

pub const Node = @import("Node.zig");
pub const Sync = @import("Sync.zig");
pub const TrustStore = @import("TrustStore.zig");
pub const UUID = @import("UUID.zig");
pub const components = @import("components/root.zig");
pub const interfaces = @import("interfaces/root.zig");

test "ref all" {
    std.testing.refAllDecls(@import("TrustStore.zig"));
    std.testing.refAllDecls(@import("openssh.zig"));
    std.testing.refAllDecls(UUID);
    std.testing.refAllDecls(components.storage);
}
