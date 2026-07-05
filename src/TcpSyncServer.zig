const TcpSyncServer = @This();

const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const Profile = @import("Profile.zig");
const Storage = @import("Storage.zig");
const sync = @import("sync.zig");

accept_fut: Io.Future(void),
allocator: std.mem.Allocator,
config: Config,
io: Io,
profile: Profile,
server: Io.net.Server,
storage: *Storage,

pub fn init(
    allocator: std.mem.Allocator,
    io: Io,
    config: Config,
    profile: Profile,
    storage: *Storage,
) !*TcpSyncServer {
    const self = try allocator.create(TcpSyncServer);
    errdefer allocator.destroy(self);
    self.* = .{
        .accept_fut = undefined,
        .allocator = allocator,
        .config = config,
        .io = io,
        .profile = profile,
        .server = undefined,
        .storage = storage,
    };

    const addr = try Io.net.IpAddress.parse("0.0.0.0", self.config.ip_port_config.sync_port_ingress);
    self.server = try addr.listen(io, .{ .mode = .stream, .protocol = .tcp });
    errdefer self.server.deinit(io);

    self.accept_fut = try io.concurrent(accept_loop, .{self});
    errdefer self.accept_fut.cancel(io);
    return self;
}

pub fn deinit(self: *TcpSyncServer, io: Io) void {
    self.accept_fut.cancel(io);
}

fn accept_loop(self: *TcpSyncServer) void {
    std.log.info("Starting TCP sync server on 0.0.0.0:{}", .{self.config.ip_port_config.sync_port_ingress});
    while (true) {
        const stream = self.server.accept(self.io) catch |err| {
            std.log.err("Failed to accept TCP sync connection: {}", .{err});
            continue;
        };
        _ = self.io.concurrent(handle_stream, .{ self, stream }) catch {
            self.handle_stream(stream);
            continue;
        };
    }
}

fn handle_stream(self: *TcpSyncServer, stream: Io.net.Stream) void {
    defer stream.close(self.io);

    var read_buf: [8192]u8 = undefined;
    var reader = stream.reader(self.io, &read_buf);

    var write_buf: [8192]u8 = undefined;
    var writer = stream.writer(self.io, &write_buf);

    sync.sync(
        self.allocator,
        self.io,
        self.config,
        self.profile,
        self.storage,
        &reader.interface,
        &writer.interface,
    ) catch |err| {
        std.log.err("TCP server failed to sync: {}", .{err});
    };
}
