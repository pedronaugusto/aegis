//! The timeout of one park, for a wait that parks again until its caller's deadline has passed.
const std = @import("std");
const Io = std.Io;

/// `std.Io.Threaded` hands the system a timespec, whose seconds are as wide as a word on the 32-bit
/// targets: past this, 68 years, the conversion stops the program. A 64-bit one holds any timeout.
const longest: Io.Duration = .fromSeconds(std.math.maxInt(i32));

/// `deadline` as one park can be given it: as it is, or `longest` where more is left. The caller looks at
/// `deadline` itself after each park, so a park cut short is a spurious wakeup and never a timeout.
pub inline fn once(io: Io, deadline: Io.Timeout) Io.Timeout {
    return if (comptime @bitSizeOf(usize) < 64) within(io, deadline, longest) else deadline;
}

fn within(io: Io, deadline: Io.Timeout, most: Io.Duration) Io.Timeout {
    const left = deadline.toDurationFromNow(io) orelse return .none;
    if (left.raw.nanoseconds <= most.nanoseconds) return deadline;
    return .{ .duration = .{ .raw = most, .clock = left.clock } };
}

const t = std.testing;

test "a park takes a deadline as it is within the longest, and the longest past it, on the deadline's clock" {
    const most: Io.Duration = .fromSeconds(1000);
    try t.expectEqual(Io.Timeout.none, within(t.io, .none, most));
    for ([_]Io.Clock{ .real, .awake, .boot }) |clock| {
        const now = clock.now(t.io);
        for ([_]i64{ -1000, 0, 500 }) |seconds| {
            const near: Io.Timeout = .{ .deadline = now.addDuration(.fromSeconds(seconds)).withClock(clock) };
            try t.expectEqual(near, within(t.io, near, most));
        }
        const cut: Io.Timeout = .{ .duration = .{ .raw = most, .clock = clock } };
        for ([_]Io.Timestamp{ now.addDuration(.fromSeconds(5000)), .fromNanoseconds(std.math.maxInt(i96)) }) |far| {
            try t.expectEqual(cut, within(t.io, .{ .deadline = far.withClock(clock) }, most));
        }
    }
}
