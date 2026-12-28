//! A meeting of a fixed number of tasks, round after round: none goes on before all have arrived.
const std = @import("std");
const Io = std.Io;
const Atomic = @import("Atomic.zig").Atomic;
const int = @import("int.zig");

/// A point a fixed number of tasks reach together: each arrives and waits, and the last to arrive lets the
/// round go. Where `Signal` is given once and `Pulse` again and again by one side to another, here every task
/// is both sides. For work done in steps, where a step reads what every task wrote in the one before: all that
/// was written before arriving is seen by every task after its wait.
///
/// A round leaves nothing to reset: the tasks may meet again at once, and one that is slow to wake from a round
/// is not caught in the next. The whole state is one 32-bit word that counts arrivals, `parties` to a round.
///
/// Meant for as many tasks as there are parties. With more, rounds are made up by whoever comes, and a waiter
/// that slept while the word came round to the number it saw, at least 255 rounds, would sleep on; tasks no
/// more than the parties cannot do that, since each round needs them all. It is stated, not handled.
///
/// Ownership: the Barrier belongs to whoever made it, which keeps it in place (never moved or copied once
/// another task can reach it) and alive until every wait has returned.
pub const Barrier = struct {
    /// Private: arrivals so far, back to zero at the greatest multiple of the parties it holds.
    aegis_arrivals: Atomic(Arrivals) = .init(@fromBackingInt(0)),
    /// Private: the arrivals a round takes.
    aegis_parties: Parties,

    const Arrivals = enum(u32) { _ };

    /// How many tasks meet: one to 2^24, so a barrier of none does not compile. `.literal(4)` where the number is
    /// written, `Parties.init(n)` where it is known only at run time.
    pub const Parties = int.Ranged(u32, 1, 1 << 24);
    pub const WaitTimeoutError = error{Timeout} || Io.Cancelable;

    pub fn init(parties: Parties) Barrier {
        return .{ .aegis_parties = parties };
    }

    /// Arrives, and waits until as many tasks have as there are parties. True for one task of each round, the
    /// one that completed it, for a step a single task does: the others are already on their way.
    ///
    /// A cancellation point for a task that waits; the one that completes the round does not. `Canceled` takes
    /// the arrival back, so the round then wants another in its place. Where the round was complete before the
    /// arrival could be taken back the wait has succeeded, and the cancel comes at the next cancellation point.
    pub fn wait(self: *Barrier, io: Io) Io.Cancelable!bool {
        const seen = self.arrive(io) orelse return true;
        const round = self.roundOf(seen);
        while (true) {
            const now = self.aegis_arrivals.load(.acquire);
            if (self.roundOf(now) != round) return false;
            self.aegis_arrivals.wait(io, now) catch |err| {
                if (self.withdraw(round)) return err;
                io.recancel();
                return false;
            };
        }
    }

    /// As `wait`, never canceled.
    pub fn waitUncancelable(self: *Barrier, io: Io) bool {
        const seen = self.arrive(io) orelse return true;
        const round = self.roundOf(seen);
        while (true) {
            const now = self.aegis_arrivals.load(.acquire);
            if (self.roundOf(now) != round) return false;
            self.aegis_arrivals.waitUncancelable(io, now);
        }
    }

    /// As `wait`, giving up with `error.Timeout` once `timeout` has passed, which takes the arrival back as
    /// `Canceled` does; a round complete by then is a success. A spurious wakeup before that waits again.
    pub fn waitTimeout(self: *Barrier, io: Io, timeout: Io.Timeout) WaitTimeoutError!bool {
        const deadline = timeout.toDeadline(io);
        const seen = self.arrive(io) orelse return true;
        const round = self.roundOf(seen);
        while (true) {
            const now = self.aegis_arrivals.load(.acquire);
            if (self.roundOf(now) != round) return false;
            if (deadline.toDurationFromNow(io)) |left| if (left.raw.nanoseconds <= 0) {
                return if (self.withdraw(round)) error.Timeout else false;
            };
            self.aegis_arrivals.waitTimeout(io, now, deadline) catch |err| {
                if (self.withdraw(round)) return err;
                io.recancel();
                return false;
            };
        }
    }

    /// Counts one arrival: the word it left, or null when that completed the round and woke the others.
    fn arrive(self: *Barrier, io: Io) ?Arrivals {
        const parties = self.aegis_parties.widen(u32);
        var seen = self.aegis_arrivals.load(.monotonic);
        while (true) {
            // Never past the word: a completed round leaves zero unless a whole one more fits above it.
            const count = @backingInt(seen) + 1;
            const completes = count % parties == 0;
            const next: Arrivals = @fromBackingInt(if (completes and std.math.maxInt(u32) - count < parties) 0 else count);
            // Release what this task wrote to the others, acquire what those before it wrote.
            seen = self.aegis_arrivals.cmpxchgWeak(seen, next, .acq_rel, .monotonic) orelse {
                if (!completes) return next;
                self.aegis_arrivals.wake(io, std.math.maxInt(u32));
                return null;
            };
        }
    }

    /// Takes one arrival back while `round` is still open; false when it was completed first.
    fn withdraw(self: *Barrier, round: u32) bool {
        var seen = self.aegis_arrivals.load(.acquire);
        while (self.roundOf(seen) == round) {
            // The round is open and holds this task's arrival, so the count is above the round's first.
            const less: Arrivals = @fromBackingInt(@backingInt(seen) - 1);
            seen = self.aegis_arrivals.cmpxchgWeak(seen, less, .monotonic, .acquire) orelse return true;
        }
        return false;
    }

    fn roundOf(self: *const Barrier, arrivals: Arrivals) u32 {
        return @backingInt(arrivals) / self.aegis_parties.widen(u32);
    }
};

const t = std.testing;

test "a barrier of one lets its task through every time, as the one that completed the round" {
    var barrier: Barrier = .init(.literal(1));
    for (0..3) |_| {
        try t.expect(try barrier.wait(t.io));
        try t.expect(barrier.waitUncancelable(t.io));
        try t.expect(try barrier.waitTimeout(t.io, .none));
    }
    try t.expectError(error.OutOfRange, Barrier.Parties.init(0));
}

test "a wait no one joins times out and takes its arrival back" {
    var barrier: Barrier = .init(.literal(2));
    const brief: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(1), .clock = .awake } };
    for (0..3) |_| {
        try t.expectError(error.Timeout, barrier.waitTimeout(t.io, brief));
        try t.expectEqual(@as(u32, 0), @backingInt(barrier.aegis_arrivals.load(.acquire)));
    }
}

test "the count goes back to zero at the last whole round the word holds" {
    // 2^32 - 1 is 1431655765 threes, so the last round that has another above it ends at 2^32 - 4.
    var barrier: Barrier = .init(.literal(3));
    const last = std.math.maxInt(u32) - 3;
    barrier.aegis_arrivals = .init(@fromBackingInt(last - 1));
    try t.expect(barrier.arrive(t.io) == null);
    try t.expectEqual(@as(u32, last), @backingInt(barrier.aegis_arrivals.load(.acquire)));
    const open = barrier.arrive(t.io).?;
    _ = barrier.arrive(t.io).?;
    try t.expect(barrier.arrive(t.io) == null);
    try t.expectEqual(@as(u32, 0), @backingInt(barrier.aegis_arrivals.load(.acquire)));
    // An arrival counted in that last round finds it over.
    try t.expect(!barrier.withdraw(barrier.roundOf(open)));
    // The most parties there can be: 2^24 of them leave 255 rounds, for a 256th would end past the word.
    var wide: Barrier = .init(.literal(1 << 24));
    wide.aegis_arrivals = .init(@fromBackingInt((255 << 24) - 1));
    try t.expect(wide.arrive(t.io) == null);
    try t.expectEqual(@as(u32, 0), @backingInt(wide.aegis_arrivals.load(.acquire)));
}
