//! A meeting of a fixed number of tasks, round after round: none goes on before all have arrived.
const std = @import("std");
const Io = std.Io;
const Atomic = @import("Atomic.zig").Atomic;
const Guarded = @import("Guarded.zig").Guarded;
const Pulse = @import("Pulse.zig").Pulse;
const int = @import("int.zig");

/// A point a fixed number of tasks reach together: each arrives and waits, and the last to arrive lets the
/// round go. Where `Signal` is given once and `Pulse` again and again by one side to another, here every task
/// is both sides. For work done in steps, where a step reads what every task wrote in the one before: all that
/// was written before arriving is seen by every task after its wait.
///
/// A round leaves nothing to reset: the tasks may meet again at once, and one that is slow to wake from a round
/// is not caught in the next. There may be more tasks than parties; rounds are then made up by whoever comes.
///
/// A waiter keeps the number of its round, of 2^40, and sleeps on a `Pulse` that moves once a round. The one
/// thing it can miss is what a `Pulse` states: exactly 2^32 rounds passing between two of its own instructions,
/// the read of the pulse and the sleep on it, and only with more tasks than parties.
///
/// Arriving and leaving are one atomic exchange of 64 bits. Where the target is narrower than that, the exchange
/// is a compare and a store under a spin lock.
///
/// Ownership: the Barrier belongs to whoever made it, which keeps it in place (never moved or copied once
/// another task can reach it) and alive until every wait has returned.
pub const Barrier = struct {
    /// Private: the open round's number and how many have arrived in it, exchanged as one.
    aegis_arrivals: Cell = .init(.of(0, 0)),
    /// Private: moves once for every round completed; what the waiters sleep on.
    aegis_passed: Pulse = .init(),
    /// Private: the arrivals a round takes.
    aegis_parties: Parties,

    const Cell = if (@bitSizeOf(usize) >= 64) Atomic(Arrivals) else Locked;
    const Round = u40;

    /// The low 24 bits are the arrivals in the open round, always fewer than the parties; above them its number.
    const Arrivals = enum(u64) {
        _,
        fn of(number: Round, arrived: u24) Arrivals {
            return @fromBackingInt((@as(u64, number) << 24) | arrived);
        }
        fn round(self: Arrivals) Round {
            return @intCast(@backingInt(self) >> 24); // safe: 40 of the 64 bits are left
        }
        fn count(self: Arrivals) u24 {
            return @truncate(@backingInt(self)); // safe: the count is the low 24 bits
        }
        /// One arrival more in the same round; the count stays below 2^24, so nothing reaches the number.
        fn plusOne(self: Arrivals) Arrivals {
            return @fromBackingInt(@backingInt(self) + 1);
        }
        /// One arrival less in the same round, where there is one.
        fn lessOne(self: Arrivals) Arrivals {
            return @fromBackingInt(@backingInt(self) - 1);
        }
    };

    /// The cell of a target with no 64-bit atomics: the operations of the atomic one this file uses, each a lock's
    /// short section, whose acquire and release are at least the orders asked for.
    const Locked = struct {
        aegis_held: Guarded(Arrivals),
        fn init(value: Arrivals) Locked {
            return .{ .aegis_held = .init(value) };
        }
        fn load(self: *Locked, _: std.lang.AtomicOrder) Arrivals {
            var held = self.aegis_held.acquire();
            defer held.deinit();
            return held.value().*;
        }
        fn cmpxchgWeak(self: *Locked, expected: Arrivals, new: Arrivals, _: std.lang.AtomicOrder, _: std.lang.AtomicOrder) ?Arrivals {
            var held = self.aegis_held.acquire();
            defer held.deinit();
            const found = held.value().*;
            if (found != expected) return found;
            held.value().* = new;
            return null;
        }
    };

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
        const round = self.arrive(io) orelse return true;
        while (true) {
            // The pulse is read before the round, so a round completed after this read moves it past `seen`.
            const seen = self.aegis_passed.current();
            if (self.over(round)) return false;
            _ = self.aegis_passed.waitPast(io, seen) catch |err| {
                if (self.withdraw(round)) return err;
                io.recancel();
                return false;
            };
        }
    }

    /// As `wait`, never canceled.
    pub fn waitUncancelable(self: *Barrier, io: Io) bool {
        const round = self.arrive(io) orelse return true;
        while (true) {
            const seen = self.aegis_passed.current();
            if (self.over(round)) return false;
            _ = self.aegis_passed.waitPastUncancelable(io, seen);
        }
    }

    /// As `wait`, giving up with `error.Timeout` once `timeout` has passed, which takes the arrival back as
    /// `Canceled` does; a round complete by then is a success. A spurious wakeup before that waits again.
    pub fn waitTimeout(self: *Barrier, io: Io, timeout: Io.Timeout) WaitTimeoutError!bool {
        const deadline = timeout.toDeadline(io);
        const round = self.arrive(io) orelse return true;
        while (true) {
            const seen = self.aegis_passed.current();
            if (self.over(round)) return false;
            _ = self.aegis_passed.waitPastTimeout(io, seen, deadline) catch |err| {
                if (self.withdraw(round)) return err;
                switch (err) {
                    error.Canceled => io.recancel(),
                    error.Timeout => {},
                }
                return false;
            };
        }
    }

    /// Counts one arrival: the round it is in, or null when it completed that round and woke the others.
    fn arrive(self: *Barrier, io: Io) ?Round {
        const parties = self.aegis_parties.widen(u32);
        var seen = self.aegis_arrivals.load(.monotonic);
        // Each exchange releases what this task wrote to the others, and acquires what those before it wrote.
        while (true) {
            const round = seen.round();
            if (@as(u32, seen.count()) + 1 == parties) {
                seen = self.aegis_arrivals.cmpxchgWeak(seen, .of(round +% 1, 0), .acq_rel, .monotonic) orelse {
                    self.aegis_passed.bump(io);
                    return null;
                };
            } else {
                // The count stays below the parties, and those are 2^24 at the most.
                seen = self.aegis_arrivals.cmpxchgWeak(seen, seen.plusOne(), .acq_rel, .monotonic) orelse return round;
            }
        }
    }

    /// Whether `round` was completed; acquires what its tasks wrote before they arrived.
    fn over(self: *Barrier, round: Round) bool {
        return self.aegis_arrivals.load(.acquire).round() != round;
    }

    /// Takes one arrival back while `round` is still open; false when it was completed first.
    fn withdraw(self: *Barrier, round: Round) bool {
        var seen = self.aegis_arrivals.load(.acquire);
        while (seen.round() == round) {
            // The round is open and holds this task's arrival, so the count is above zero.
            // Acquire on failure for a round found complete; an exchange asks no less for its success.
            seen = self.aegis_arrivals.cmpxchgWeak(seen, seen.lessOne(), .acquire, .acquire) orelse return true;
        }
        return false;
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
        try t.expectEqual(Barrier.Arrivals.of(0, 0), barrier.aegis_arrivals.load(.acquire));
    }
}

test "a waiter finds its round over however many rounds have passed, and the number after the last is zero" {
    // The most parties there can be: the arrivals fill the low bits and never reach the number.
    const most = 1 << 24;
    var wide: Barrier = .init(.literal(most));
    wide.aegis_arrivals = .init(.of(0, most - 2));
    const mine = wide.arrive(t.io).?;
    try t.expect(!wide.over(mine));
    for (1..1000) |passed| {
        try t.expect(wide.arrive(t.io) == null);
        try t.expectEqual(Barrier.Arrivals.of(@intCast(passed), 0), wide.aegis_arrivals.load(.acquire));
        try t.expect(wide.over(mine) and !wide.withdraw(mine));
        wide.aegis_arrivals = .init(.of(@intCast(passed), most - 1));
    }

    var barrier: Barrier = .init(.literal(2));
    barrier.aegis_arrivals = .init(.of(std.math.maxInt(Barrier.Round), 0));
    const last = barrier.arrive(t.io).?;
    try t.expect(barrier.arrive(t.io) == null);
    try t.expectEqual(Barrier.Arrivals.of(0, 0), barrier.aegis_arrivals.load(.acquire));
    try t.expect(!barrier.withdraw(last));
}

test "the cell of a narrow target exchanges as the atomic one does" {
    var cell: Barrier.Locked = .init(.of(3, 1));
    try t.expectEqual(Barrier.Arrivals.of(3, 1), cell.cmpxchgWeak(.of(3, 0), .of(9, 9), .acq_rel, .monotonic).?);
    try t.expectEqual(Barrier.Arrivals.of(3, 1), cell.load(.acquire));
    try t.expect(cell.cmpxchgWeak(.of(3, 1), .of(4, 0), .acq_rel, .monotonic) == null);
    try t.expectEqual(Barrier.Arrivals.of(4, 0), cell.load(.acquire));
}
