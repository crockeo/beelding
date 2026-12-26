const std = @import("std");

/// Loads the user's home directorr.
/// If the `HOME` env var is set, use that.
/// Otherwise extract it from the /etc/passwd file.
///
/// Depends on libc :(
pub fn get_home(allocator: std.mem.Allocator) error{ HomeNotFound, OutOfMemory }![]const u8 {
    var buf: [1024]u8 = undefined;
    const home_raw = get_home_raw(&buf) orelse {
        return error.HomeNotFound;
    };
    return allocator.dupe(u8, home_raw[0..std.mem.len(home_raw)]);
}

fn get_home_raw(buf: []u8) ?[*:0]const u8 {
    const maybe_home = std.c.getenv("HOME");
    if (maybe_home) |home| {
        return home;
    }

    const uid = std.c.getuid();

    var passwd: std.c.passwd = undefined;
    var maybe_result: ?*std.c.passwd = undefined;
    if (std.c.getpwuid_r(uid, &passwd, buf.ptr, buf.len, &maybe_result) != 0) {
        return null;
    }
    if (maybe_result) |result| {
        return result.dir;
    }
    return null;
}

pub fn expand_home(
    allocator: std.mem.Allocator,
    home: []const u8,
    path: []const u8,
) error{OutOfMemory}![]const u8 {
    if (path.len == 0 or path[0] != '~') {
        return allocator.dupe(u8, path);
    }
    const buf = try allocator.alloc(u8, home.len + path.len - 1);
    var writer = std.Io.Writer.fixed(buf);
    _ = writer.write(home) catch unreachable;
    _ = writer.write(path[1..]) catch unreachable;
    return buf;
}

test "expand_home works no-op" {
    const rendered_path = try expand_home(std.testing.allocator, "HOMEDIR", "path/to/something");
    defer std.testing.allocator.free(rendered_path);
    try std.testing.expectEqualSlices(
        u8,
        "path/to/something",
        rendered_path,
    );
}

test "expand_home works null" {
    const rendered_path = try expand_home(std.testing.allocator, "HOMEDIR", "");
    defer std.testing.allocator.free(rendered_path);
    try std.testing.expectEqualSlices(
        u8,
        "",
        rendered_path,
    );
}

test "expand_home works single instance" {
    const rendered_path = try expand_home(std.testing.allocator, "HOMEDIR", "~/src/beelding");
    defer std.testing.allocator.free(rendered_path);
    try std.testing.expectEqualSlices(
        u8,
        "HOMEDIR/src/beelding",
        rendered_path,
    );
}

test "expand_home does not replace interceding tilde" {
    const rendered_path = try expand_home(std.testing.allocator, "HOMEDIR", "src/~/beelding");
    defer std.testing.allocator.free(rendered_path);
    try std.testing.expectEqualSlices(
        u8,
        "src/~/beelding",
        rendered_path,
    );
}
