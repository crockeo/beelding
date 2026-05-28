const std = @import("std");
const Io = std.Io;

const discovery = @import("discovery.zig");

pub fn main(init: std.process.Init) !void {
    var d = try discovery.Discovery.init(init.gpa, init.io);
    defer d.deinit();
}
