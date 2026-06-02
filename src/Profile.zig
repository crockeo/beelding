const Profile = @This();

const Config = @import("Config.zig");

pub fn load_or_generate(config: Config) !Profile {
    _ = config; // autofix
}
