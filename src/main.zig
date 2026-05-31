const std = @import("std");
const Io = std.Io;

const discovery = @import("discovery.zig");

pub fn main(init: std.process.Init) !void {
    var threaded = std.Io.Threaded.init(init.gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const node_id = blk: {
        var buf: [16]u8 = undefined;
        std.Io.random(io, &buf);
        break :blk discovery.NodeID.from_buf(&buf);
    };

    var d = try discovery.Discovery.init(init.gpa, io, node_id);
    defer d.deinit();

    while (true) {
        const peers = try d.peers(init.gpa);
        defer init.gpa.free(peers);

        std.log.info("--- Peers", .{});
        for (peers) |peer_node_id| {
            std.log.info("Connected to: {}", .{peer_node_id.uuid6});
        }
        std.log.info("--- End Peers", .{});
        try std.Io.sleep(io, std.Io.Duration.fromSeconds(1), std.Io.Clock.cpu_process);
    }
}
