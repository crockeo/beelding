const UdpDiscovery = @This();

const std = @import("std");
const Io = std.Io;

const Discovery = @import("../../interfaces/Discovery.zig");

const MAX_PACKET_SIZE = 1200;

allocator: std.mem.Allocator,
interface: Discovery,
socket: Io.net.Socket,
targets: []const Io.net.IpAddress,

pub fn init(
    allocator: std.mem.Allocator,
    io: Io,
    address: Io.net.IpAddress,
    targets: []const Io.net.IpAddress,
) !UdpDiscovery {
    const owned_targets = try allocator.dupe(Io.net.IpAddress, targets);
    errdefer allocator.free(owned_targets);
    return .{
        .allocator = allocator,
        .interface = .{
            .vtable = &.{
                .announce = &announce,
                .receive = &receive,
            },
        },
        .socket = try address.bind(io, .{
            .allow_broadcast = true,
            .mode = .dgram,
            .protocol = .udp,
        }),
        .targets = owned_targets,
    };
}

pub fn deinit(self: *UdpDiscovery, io: Io) void {
    self.socket.close(io);
    self.allocator.free(self.targets);
}

fn announce(d: *Discovery, io: Io, announcement: []const u8) Discovery.Error!void {
    const self: *UdpDiscovery = @fieldParentPtr("interface", d);
    if (announcement.len > MAX_PACKET_SIZE) {
        return error.AnnouncementTooLarge;
    }

    var first_error: ?Discovery.Error = null;
    for (self.targets) |*target| {
        self.socket.send(io, target, announcement) catch |err| {
            if (err == error.Canceled) {
                return error.Canceled;
            }
            first_error = first_error orelse err;
        };
    }
    if (first_error) |err| {
        return err;
    }
}

fn receive(d: *Discovery, allocator: std.mem.Allocator, io: Io) Discovery.Error!Discovery.Received {
    const self: *UdpDiscovery = @fieldParentPtr("interface", d);
    var buffer: [MAX_PACKET_SIZE]u8 = undefined;
    while (true) {
        const message = try self.socket.receive(io, &buffer);
        if (message.flags.trunc) {
            continue;
        }
        return .{
            .announcement = try allocator.dupe(u8, message.data),
            .source = message.from,
        };
    }
}
