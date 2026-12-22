const MulticastBroadcaster = @This();

const std = @import("std");
const Io = std.Io;

const Config = @import("../Config.zig");
const Discovery = @import("../Discovery.zig");
const Profile = @import("../Profile.zig");

config: Config,
interface: Discovery.Broadcaster,
profile: Profile,
socket: Io.net.Socket,

pub fn init(config: Config, profile: Profile, socket: Io.net.Socket) MulticastBroadcaster {
    return .{
        .config = config,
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
    const packet = Discovery.Packet{
        .public_key = self.profile.key_pair.public_key,
        .sync_port = self.config.ip_port_config.sync_port_ingress,
    };
    try self.socket.send(
        io,
        &.{
            .ip4 = .{
                .bytes = [4]u8{ 255, 255, 255, 255 },
                .port = self.config.ip_port_config.discovery_port_egress,
            },
        },
        &packet.to_buf(),
    );
}
