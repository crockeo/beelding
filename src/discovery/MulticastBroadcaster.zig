const MulticastBroadcaster = @This();

const std = @import("std");
const Io = std.Io;

const Discovery = @import("../Discovery.zig");
const Profile = @import("../Profile.zig");
const constants = @import("../constants.zig");

interface: Discovery.Broadcaster,
profile: Profile,
socket: Io.net.Socket,

pub fn init(profile: Profile, socket: Io.net.Socket) MulticastBroadcaster {
    return .{
        .interface = .{
            .vtable = &.{
                .broadcast = broadcast,
            },
        },
        .profile = profile,
        .socket = socket,
    };
}

fn broadcast(interface: *const Discovery.Broadcaster, io: Io) Discovery.Error!void {
    const self: *const MulticastBroadcaster = @fieldParentPtr("interface", interface);
    const packet = Discovery.Packet{ .public_key = self.profile.key_pair.public_key };
    try self.socket.send(
        io,
        &.{
            .ip4 = .{
                .bytes = [4]u8{ 255, 255, 255, 255 },
                .port = constants.DISCOVERY_PORT,
            },
        },
        &packet.to_buf(),
    );
}
