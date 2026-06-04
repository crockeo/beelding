const Config = @This();

const std = @import("std");
const Io = std.Io;

/// The path to the private key file which identifies this machine.
private_key_path: []const u8,

/// The path to the public key file which identifies this machine.
public_key_path: []const u8,

pub fn load_default(
    allocator: std.mem.Allocator,
    io: Io,
    environ_map: *const std.process.Environ.Map,
) !Config {
    var base_config: NullableConfig = .{};
    defer base_config.deinit(allocator);

    if (try find_config_dir(allocator, io, environ_map)) |config_dir| {
        defer config_dir.close(io);
        load_from_dir(allocator, io, config_dir, &base_config) catch |err| {
            if (err != error.FileNotFound) {
                return err;
            }
        };
    }
    {
        const cwd = Io.Dir.cwd();
        load_from_dir(allocator, io, cwd, &base_config) catch |err| {
            if (err != error.FileNotFound) {
                return err;
            }
        };
    }

    return .{
        .private_key_path = base_config.private_key_path orelse try allocator.dupe(u8, "testing testing 123"),
        .public_key_path = base_config.public_key_path orelse try allocator.dupe(u8, "testing testing 123"),
    };
}

pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
    allocator.free(self.private_key_path);
    allocator.free(self.public_key_path);
}

const NullableConfig = struct {
    private_key_path: ?[]const u8 = null,
    public_key_path: ?[]const u8 = null,

    fn deinit(self: NullableConfig, allocator: std.mem.Allocator) void {
        if (self.private_key_path) |private_key_path| {
            allocator.free(private_key_path);
        }
        if (self.public_key_path) |public_key_path| {
            allocator.free(public_key_path);
        }
    }
};

fn load_from_dir(
    allocator: std.mem.Allocator,
    io: Io,
    dir: Io.Dir,
    config: *NullableConfig,
) !void {
    const contents = blk: {
        var file = try dir.openFile(io, "beelding.zon", .{
            .allow_directory = false,
            .mode = .read_only,
        });
        defer file.close(io);

        var buf: [8192]u8 = undefined;
        var reader = file.reader(io, &buf);
        var allocating = Io.Writer.Allocating.init(allocator);
        errdefer allocating.deinit();
        _ = try reader.interface.stream(&allocating.writer, .unlimited);
        break :blk try allocating.toOwnedSlice();
    };
    defer allocator.free(contents);

    // TODO: figure out how to get rid of this copy.
    // it feels SO unnecessary
    const contents_z = try allocator.dupeZ(u8, contents);
    defer allocator.free(contents_z);

    const nullable_config = try std.zon.parse.fromSliceAlloc(
        NullableConfig,
        allocator,
        contents_z,
        null,
        .{
            .ignore_unknown_fields = true,
        },
    );
    defer std.zon.parse.free(allocator, nullable_config);

    if (nullable_config.private_key_path) |private_key_path| {
        if (config.private_key_path) |existing_private_key_path| {
            allocator.free(existing_private_key_path);
        }
        config.private_key_path = try allocator.dupe(u8, private_key_path);
        errdefer allocator.free(config.private_key_path);
    }
    if (nullable_config.public_key_path) |public_key_path| {
        if (config.public_key_path) |existing_public_key_path| {
            allocator.free(existing_public_key_path);
        }
        config.public_key_path = try allocator.dupe(u8, public_key_path);
        errdefer allocator.free(config.public_key_path);
    }
}

fn find_config_dir(
    allocator: std.mem.Allocator,
    io: Io,
    environ_map: *const std.process.Environ.Map,
) !?Io.Dir {
    const dir_path = blk: {
        if (environ_map.get("XDG_CONFIG_HOME")) |xdg_config_home| {
            break :blk try std.fs.path.join(allocator, &.{ xdg_config_home, "beelding" });
        }
        if (environ_map.get("HOME")) |home| {
            break :blk try std.fs.path.join(allocator, &.{ home, ".config", "beelding" });
        }
        return null;
    };
    defer allocator.free(dir_path);
    return Io.Dir.openDirAbsolute(io, dir_path, .{}) catch |err| {
        if (err == Io.Dir.OpenError.FileNotFound) {
            return null;
        }
        return err;
    };
}
