const Config = @This();

const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;

const path = @import("path.zig");

pub const IpPortConfig = struct {
    /// The port that is used for discovery ingress.
    /// Used for listening to inbound discovery datagrams.
    discovery_port_ingress: u16 = 45171,

    /// The port that is used for discovery egress.
    /// Used to sending outbound discovery datagrams.
    discovery_port_egress: u16 = 45171,

    /// The port that is used for sync ingress.
    /// Used for listening to inbound sync streams.
    /// Advertised to peers in discovery datagrams, so that they know which port to dial.
    sync_port_ingress: u16 = 0,
};

/// Configure ingress and egress for IP ports (TCP and UDP).
/// This is typically left unset, and nodes use the default ports.
ip_port_config: IpPortConfig = .{},

/// The path to the SQLite database which stores this machine's blocks.
database_path: []const u8,

/// The path to the private key file which identifies this machine.
private_key_path: []const u8,

/// A collection of public keys that this node trusts.
trusted_public_keys: []const Ed25519.PublicKey,

/// Load the `Config` from all of the default locations, merging them into each other by specificity.
/// E.g. if global config is found and one in cwd, load both and merge cwd overwriting global config.
pub fn load_default(
    allocator: std.mem.Allocator,
    io: Io,
    environ_map: *const std.process.Environ.Map,
) !Config {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    const raw_config = blk: {
        const config_file = try find_config(arena_allocator, io, environ_map) orelse {
            break :blk RawConfig{};
        };
        defer config_file.close(io);
        break :blk try RawConfig.load(arena_allocator, io, config_file);
    };

    return try raw_config.realize(allocator);
}

pub fn load(allocator: std.mem.Allocator, io: Io, config_path: []const u8) !Config {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const config_file = try Io.Dir.openFileAbsolute(io, config_path, .{});
    defer config_file.close(io);
    const raw_config = try RawConfig.load(arena.allocator(), io, config_file);
    return try raw_config.realize(allocator);
}

pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
    allocator.free(self.database_path);
    allocator.free(self.private_key_path);
    allocator.free(self.trusted_public_keys);
}

// Note that nothing here and below ever frees any memory,
// because it is only called inside of an ArenaAllocator
// which frees all of it inside of `load_default` above.

const RawConfig = struct {
    ip_port_config: IpPortConfig = .{},
    database_path: ?[]const u8 = null,
    private_key_path: ?[]const u8 = null,
    trusted_public_keys: ?[]const []const u8 = null,

    fn load(allocator: std.mem.Allocator, io: Io, file: Io.File) !RawConfig {
        const contents = blk: {
            var read_buf: [8192]u8 = undefined;
            var reader = file.reader(io, &read_buf);
            var writer = Io.Writer.Allocating.init(allocator);
            _ = try reader.interface.stream(&writer.writer, .unlimited);
            break :blk try writer.toOwnedSliceSentinel(0);
        };
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        return try std.zon.parse.fromSlice(RawConfig, .{
            .gpa = allocator,
            .arena = allocator,
            .source = contents,
            .diagnostics = &diagnostics,
        });
    }

    fn realize(self: RawConfig, allocator: std.mem.Allocator) !Config {
        const home = try path.get_home(allocator);
        defer allocator.free(home);

        const database_path = try path.expand_home(
            allocator,
            home,
            self.database_path orelse "~/.local/share/beelding/beelding.db",
        );
        errdefer allocator.free(database_path);

        const private_key_path = try path.expand_home(
            allocator,
            home,
            self.private_key_path orelse "~/.config/beelding/node_key",
        );
        errdefer allocator.free(private_key_path);

        const trusted_public_keys = blk: {
            const raw_trusted_public_keys = self.trusted_public_keys orelse break :blk &.{};

            const trusted_public_keys = try allocator.alloc(Ed25519.PublicKey, raw_trusted_public_keys.len);
            errdefer allocator.free(trusted_public_keys);
            for (0.., raw_trusted_public_keys) |i, raw_trusted_public_key| {
                trusted_public_keys[i] = try parse_trusted_public_key(raw_trusted_public_key);
            }

            break :blk trusted_public_keys;
        };
        errdefer allocator.free(trusted_public_keys);

        return .{
            .ip_port_config = self.ip_port_config,
            .database_path = database_path,
            .private_key_path = private_key_path,
            .trusted_public_keys = trusted_public_keys,
        };
    }
};

fn find_config(
    allocator: std.mem.Allocator,
    io: Io,
    environ_map: *const std.process.Environ.Map,
) !?Io.File {
    blk: {
        return Io.Dir.cwd().openFile(io, "beelding.zon", .{}) catch |err| {
            if (err == error.FileNotFound) {
                break :blk;
            }
            return err;
        };
    }
    const env_var_names: [2][]const u8 = .{ "XDG_CONFIG_HOME", "HOME" };
    for (env_var_names) |env_var_name| {
        const xdg_config_home = environ_map.get(env_var_name) orelse continue;
        const dir_path = try std.fs.path.join(allocator, &.{ xdg_config_home, "beelding" });
        const dir = Io.Dir.openDirAbsolute(io, dir_path, .{}) catch |err| {
            if (err == error.FileNotFound) {
                continue;
            }
            return err;
        };
        defer dir.close(io);
        return dir.openFile(io, "beelding.zon", .{}) catch |err| {
            if (err == error.FileNotFound) {
                continue;
            }
            return err;
        };
    }
    return null;
}

fn parse_trusted_public_key(raw_trusted_public_key: []const u8) error{InvalidKeyFormat}!Ed25519.PublicKey {
    // TODO: this is low key AI slop, but I have to leave for a wedding!
    // I want to do a pass of this as a human later.
    // Forgive me in the meantime.
    var it = std.mem.splitScalar(u8, raw_trusted_public_key, ' ');
    const key_type = it.next() orelse return error.InvalidKeyFormat;
    const encoded = it.next() orelse return error.InvalidKeyFormat;

    if (!std.mem.eql(u8, key_type, "ssh-ed25519")) return error.InvalidKeyFormat;

    const decoded_len = std.base64.standard.Decoder.calcSizeForSlice(encoded) catch return error.InvalidKeyFormat;
    var decoded: [256]u8 = undefined;
    if (decoded_len > decoded.len) return error.InvalidKeyFormat;
    std.base64.standard.Decoder.decode(decoded[0..decoded_len], encoded) catch {
        return error.InvalidKeyFormat;
    };

    // SSH wire format: [uint32 type_len][type]["ssh-ed25519"][uint32 key_len][key_bytes]
    if (decoded_len < 4) return error.InvalidKeyFormat;
    const type_len = std.mem.readInt(u32, decoded[0..4], .big);
    const type_end = 4 + type_len;
    if (type_end + 4 > decoded_len) return error.InvalidKeyFormat;
    if (!std.mem.eql(u8, decoded[4..type_end], "ssh-ed25519")) return error.InvalidKeyFormat;

    const key_len = std.mem.readInt(u32, decoded[type_end..][0..4], .big);
    const key_start = type_end + 4;
    if (key_len != 32 or key_start + key_len != decoded_len) return error.InvalidKeyFormat;

    return .{ .bytes = decoded[key_start..][0..32].* };
}
