const std = @import("std");
const Io = std.Io;

const constants = @import("constants.zig");

const TailscaleStatusPeer = struct {
    TailscaleIPs: []const []const u8,
};

const TailscaleStatus = struct {
    Peer: std.json.ArrayHashMap(TailscaleStatusPeer),
};

// TODO: build a module to integrate with tailscale
// so that we can discover peers who are on the other side
// of a tailscale network
pub fn discover_tailscale_peers(allocator: std.mem.Allocator, io: Io) ![]const Io.net.IpAddress {
    // TODO: prefer to do this through the UDS if it exists.
    //
    // Linux = /var/run/tailscale/tailscaled.socket
    // Darwin = /var/run/tailscaled.socket

    var proc = try std.process.spawn(io, .{
        .argv = &.{ "tailscale", "status", "--json" },
        .stdout = .pipe,
    });
    var stdout = proc.stdout.?;

    var arena = std.heap.ArenaAllocator.init(allocator);
    const arena_allocator = arena.allocator();
    defer arena.deinit();

    // TODO: do this streaming? idk how for now
    const buf = blk: {
        var read_buf: [1024]u8 = undefined;
        var reader = stdout.reader(io, &read_buf);

        var allocating = std.Io.Writer.Allocating.init(arena_allocator);
        while (true) {
            _ = reader.streamMode(&allocating.writer, .unlimited, .streaming) catch |err| {
                if (err == error.EndOfStream) {
                    break;
                }
                return err;
            };
        }
        break :blk try allocating.toOwnedSlice();
    };

    const status = try std.json.parseFromSliceLeaky(
        TailscaleStatus,
        arena_allocator,
        buf,
        .{ .ignore_unknown_fields = true },
    );
    _ = try proc.wait(io);

    var peers = try allocator.alloc(Io.net.IpAddress, status.Peer.map.count());
    errdefer allocator.free(peers);

    var i: usize = 0;
    for (status.Peer.map.values()) |peer| {
        // TODO: support ipv6 here.
        // i'm just going ipv4 across the board
        // but we *should* probably try ipv6 with ipv4 fallback
        for (peer.TailscaleIPs) |peer_ip_str| {
            const peer_ip = Io.net.Ip4Address.parse(peer_ip_str, constants.DISCOVERY_PORT) catch continue;
            peers[i] = .{ .ip4 = peer_ip };
            i += 1;
            break;
        }
    }
    return peers[0..i];
}
