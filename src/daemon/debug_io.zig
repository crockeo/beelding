// See: https://codeberg.org/ziglang/zig/pulls/36010
// Doing this until I'm on a newer Zig release.
const std = @import("std");
const Io = std.Io;

pub const debug_io: Io = .{
    .userdata = base.userdata,
    .vtable = &vtable,
};

const base = Io.Threaded.global_single_threaded.io();

const vtable = blk: {
    var overridden = base.vtable.*;
    overridden.futexWait = futex_wait;
    break :blk overridden;
};

fn futex_wait(userdata: ?*anyopaque, ptr: *const u32, expected: u32, timeout: Io.Timeout) Io.Cancelable!void {
    const previous = base.swapCancelProtection(.blocked);
    defer _ = base.swapCancelProtection(previous);
    return base.vtable.futexWait(userdata, ptr, expected, timeout);
}
