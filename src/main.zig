const std = @import("std");
const Io = std.Io;

const beelding = @import("beelding");
const Node = beelding.Node;
const Profile = beelding.Profile;
const SqliteStorage = beelding.components.storage.SqliteStorage;
const Storage = beelding.interfaces.Storage;
const StreamSync = beelding.components.sync.StreamSync;
const TcpTransport = beelding.components.transport.TcpTransport;
const UUID = beelding.UUID;
const UdpDiscovery = beelding.components.discovery.UdpDiscovery;

const Config = @import("Config.zig");

const GetOperation = struct { key: UUID };
const SetOperation = struct { key: UUID, contents: []const u8 };

const Operation = union(enum) {
    get: GetOperation,
    set: SetOperation,
};

pub fn main(init: std.process.Init) !void {
    var config =
        if (init.environ_map.get("BEELDING_CONFIG_PATH")) |config_path|
            try Config.load(init.gpa, init.io, config_path)
        else
            try Config.load_default(init.gpa, init.io, init.environ_map);
    defer config.deinit(init.gpa);

    const profile = try Profile.load_or_generate(
        init.io,
        config.private_key_path,
        config.trusted_public_keys,
    );

    const ports = config.ip_port_config;

    if (std.fs.path.dirname(config.database_path)) |database_directory| {
        try Io.Dir.cwd().createDirPath(init.io, database_directory);
    }
    var storage = try SqliteStorage.init(init.gpa, config.database_path, &.{});
    defer storage.deinit();

    var discovery = try UdpDiscovery.init(
        init.gpa,
        init.io,
        try .parse("0.0.0.0", ports.discovery_port_ingress),
        &.{try .parse("255.255.255.255", ports.discovery_port_egress)},
    );
    defer discovery.deinit(init.io);

    var transport = try TcpTransport.init(init.io, try .parse("0.0.0.0", ports.sync_port_ingress));
    defer transport.deinit(init.io);

    var sync = StreamSync.init(&transport.interface, .{});

    const node = try Node.init(init.gpa, init.io, .{
        .profile = profile,
        .storage = &storage.interface,
        .discoveries = &.{&discovery.interface},
        .syncs = &.{&sync.interface},
    });
    defer node.deinit();

    var stdin = Io.File.stdin();
    defer stdin.close(init.io);

    var read_buf: [8192]u8 = undefined;
    var reader = stdin.reader(init.io, &read_buf);

    while (true) {
        const line = try reader.interface.takeSentinel('\n');

        var arena = std.heap.ArenaAllocator.init(init.gpa);
        defer arena.deinit();

        const operation = std.json.parseFromSliceLeaky(Operation, arena.allocator(), line, .{}) catch |err| {
            std.log.err("Failed to parse jsonl: {}", .{err});
            continue;
        };
        switch (operation) {
            .get => |op| try get(arena.allocator(), init.io, &storage.interface, op),
            .set => |op| try set(init.io, &storage.interface, op),
        }
    }
}

fn get(arena: std.mem.Allocator, io: Io, storage: *Storage, operation: GetOperation) !void {
    const transaction = try storage.begin(io, .read);
    defer transaction.deinit(io);

    const entries = try transaction.get(arena, io, &.{operation.key});
    const contents = if (entries.len > 0) entries[0].block.contents else null;
    if (contents) |c| {
        std.log.info("{s} = {s}", .{ operation.key.as_string(), c });
    } else {
        std.log.info("{s} not found", .{operation.key.as_string()});
    }
}

fn set(io: Io, storage: *Storage, operation: SetOperation) !void {
    const transaction = try storage.begin(io, .write);
    defer transaction.deinit(io);

    try transaction.set(io, &.{.{
        .id = operation.key,
        .modified_at = .now(io, .real),
        .kind = "beelding:cli",
        .version = 1,
        .contents = operation.contents,
    }});
    try transaction.commit(io);
    std.log.info("{s} saved", .{operation.key.as_string()});
}

test "ref all" {
    std.testing.refAllDecls(@import("path.zig"));
}
