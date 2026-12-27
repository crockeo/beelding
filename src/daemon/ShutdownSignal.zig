const ShutdownSignal = @This();

const std = @import("std");

previous_mask: std.posix.sigset_t,
signals: std.posix.sigset_t,

pub fn init() ShutdownSignal {
    var self = ShutdownSignal{
        .previous_mask = undefined,
        .signals = std.posix.sigemptyset(),
    };
    std.posix.sigaddset(&self.signals, .INT);
    std.posix.sigaddset(&self.signals, .TERM);
    std.posix.sigprocmask(std.posix.SIG.BLOCK, &self.signals, &self.previous_mask);
    return self;
}

pub fn wait(self: *const ShutdownSignal) !void {
    var signals = self.signals;
    var signal: c_int = undefined;
    if (std.c.sigwait(&signals, &signal) != 0) return error.SignalWaitFailed;
    std.posix.sigprocmask(std.posix.SIG.SETMASK, &self.previous_mask, null);
    std.log.info("Received signal {d}, shutting down", .{signal});
}
