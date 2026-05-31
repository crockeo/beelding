const std = @import("std");
const Io = std.Io;

const discovery = @import("discovery.zig");

pub fn main(init: std.process.Init) !void {
    var d = try discovery.Discovery.init(init.gpa, init.io);
    defer d.deinit();

    while (true) {
        var peers = try d.peers(init.gpa);
        defer peers.deinit();
        while (peers.next()) |node_id| {
            std.log.info("Connected to: {}", .{node_id.uuid6});
        }
        try std.Io.sleep(init.io, std.Io.Duration.fromSeconds(1), std.Io.Clock.cpu_process);
    }
}
