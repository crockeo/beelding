const std = @import("std");
const Io = std.Io;

pub fn with_timeout(
    comptime T: type,
    io: Io,
    timeout: Io.Duration,
    comptime function: anytype,
    args: std.meta.ArgsTuple(@TypeOf(function)),
) !T {
    const Outcome = union(enum) {
        finished: anyerror!T,
        expired: Io.Cancelable!void,
    };
    var outcomes: [2]Outcome = undefined;
    var race = Io.Select(Outcome).init(io, &outcomes);
    defer race.cancelDiscard();

    try race.concurrent(.finished, function, args);
    try race.concurrent(.expired, Io.sleep, .{ io, timeout, .awake });
    switch (try race.await()) {
        .finished => |result| return try result,
        .expired => |result| {
            try result;
            return error.Timeout;
        },
    }
}
