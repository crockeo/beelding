const std = @import("std");
const Io = std.Io;

const discovery = @import("discovery.zig");

pub fn main(init: std.process.Init) !void {
    var d = try discovery.Discovery.init(init.gpa, init.io);
    defer d.deinit();

    while (true) {
        var peers = d.peers();
        while (peers.next()) |node_id| {
            _ = node_id; // autofix
        }
        try std.Io.sleep(init.io, std.Io.Duration.fromSeconds(1), std.Io.Clock.cpu_process);
    }
}
