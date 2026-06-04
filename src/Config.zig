const Config = @This();

const std = @import("std");
const Io = std.Io;

const path = @import("path.zig");

/// The path to the private key file which identifies this machine.
private_key_path: []const u8,

/// The path to the public key file which identifies this machine.
public_key_path: []const u8,

/// Load the `Config` from all of the default locations, merging them into each other by specificity.
/// E.g. if global config is found and one in cwd, load both and merge cwd overwriting global config.
pub fn load_default(
    allocator: std.mem.Allocator,
    io: Io,
    environ_map: *const std.process.Environ.Map,
) !Config {
    var base_config = NullableConfig{};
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

    const home = try path.get_home(allocator);
    defer allocator.free(home);
    return .{
        .private_key_path = try path.expand_home(
            allocator,
            home,
            (base_config.private_key_path orelse "~/.config/beelding/node_key"),
        ),
        .public_key_path = try path.expand_home(
            allocator,
            home,
            (base_config.private_key_path orelse "~/.config/beelding/node_key.pub"),
        ),
    };
}

pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
    allocator.free(self.private_key_path);
    allocator.free(self.public_key_path);
}

const NullableConfig = struct {
    private_key_path: ?[]const u8 = null,
    public_key_path: ?[]const u8 = null,

    fn deinit(self: *NullableConfig, allocator: std.mem.Allocator) void {
        if (self.private_key_path) |private_key_path| {
            allocator.free(private_key_path);
        }
        if (self.public_key_path) |public_key_path| {
            allocator.free(public_key_path);
        }
    }

    fn merge(self: *NullableConfig, other: NullableConfig, allocator: std.mem.Allocator) void {
        if (other.private_key_path) |private_key_path| {
            if (self.private_key_path) |our_private_key_path| {
                allocator.free(our_private_key_path);
            }
            self.private_key_path = private_key_path;
        }
        if (other.public_key_path) |public_key_path| {
            if (self.public_key_path) |our_public_key_path| {
                allocator.free(our_public_key_path);
            }
            self.public_key_path = public_key_path;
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
        break :blk try allocating.toOwnedSliceSentinel(0);
    };
    defer allocator.free(contents);

    const nullable_config = try std.zon.parse.fromSliceAlloc(
        NullableConfig,
        allocator,
        contents,
        null,
        .{
            .ignore_unknown_fields = true,
        },
    );
    defer std.zon.parse.free(allocator, nullable_config);

    var private_key_path: ?[]const u8 = null;
    var public_key_path: ?[]const u8 = null;
    {
        errdefer {
            if (private_key_path) |p| {
                allocator.free(p);
            }
            if (public_key_path) |p| {
                allocator.free(p);
            }
        }
        if (nullable_config.private_key_path) |loaded_private_key_path| {
            private_key_path = try allocator.dupe(u8, loaded_private_key_path);
        }
        if (nullable_config.public_key_path) |loaded_public_key_path| {
            public_key_path = try allocator.dupe(u8, loaded_public_key_path);
        }
    }

    config.merge(
        .{
            .private_key_path = private_key_path,
            .public_key_path = public_key_path,
        },
        allocator,
    );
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
