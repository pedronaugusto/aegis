//! Barrier under shakedown's simulation: no task passes a round before all have arrived, one of each round is
//! told it completed it, and a cancel or a timeout takes its arrival back or finds the round complete.
const std = @import("std");
const builtin = @import("builtin");
const shake = @import("shakedown");
const a = @import("../root.zig");
const Io = std.Io;
const t = std.testing;

const parties = 3;

const State = struct {
    barrier: a.Barrier = .init(.literal(parties)),
    /// Tasks that reached each round, and how many of those were told they completed it.
    arrived: [2]std.atomic.Value(u32) = @splat(.init(0)),
    completed: [2]std.atomic.Value(u32) = @splat(.init(0)),
    early: std.atomic.Value(bool) = .init(false),

    fn step(self: *State, io: Io, rounds: usize) Io.Cancelable!void {
        for (self.arrived[0..rounds], self.completed[0..rounds]) |*arrived, *completed| {
            _ = arrived.fetchAdd(1, .monotonic);
            if (try self.barrier.wait(io)) _ = completed.fetchAdd(1, .monotonic);
            if (arrived.load(.monotonic) != parties) self.early.store(true, .monotonic);
        }
    }

    fn meet(self: *State, io: Io, comptime rounds: usize) !void {
        var others: [parties - 1]Io.Future(Io.Cancelable!void) = undefined;
        for (&others) |*other| other.* = try io.concurrent(step, .{ self, io, rounds });
        try self.step(io, rounds);
        for (&others) |*other| try other.await(io);
        try t.expect(!self.early.load(.monotonic));
        for (self.completed[0..rounds]) |*completed| try t.expectEqual(@as(u32, 1), completed.load(.monotonic));
    }
    fn once(self: *State, io: Io) !void {
        try self.meet(io, 1);
    }
    fn twice(self: *State, io: Io) !void {
        try self.meet(io, 2);
    }

    fn waitOnce(self: *State, io: Io) Io.Cancelable!bool {
        return self.barrier.wait(io);
    }

    /// Twice as many tasks as parties: whoever comes makes the two rounds up, and every task goes on.
    fn crowd(self: *State, io: Io) !void {
        self.barrier = .init(.literal(2));
        var others: [3]Io.Future(Io.Cancelable!bool) = undefined;
        for (&others) |*other| other.* = try io.concurrent(waitOnce, .{ self, io });
        var rounds: u32 = @intFromBool(try self.barrier.wait(io));
        for (&others) |*other| rounds += @intFromBool(try other.await(io));
        try t.expectEqual(@as(u32, 2), rounds);
    }

    /// A task canceled while the round is open leaves it as it was: the parties still have to come, all of them.
    fn cancel(self: *State, io: Io) !void {
        var leaving = try io.concurrent(waitOnce, .{ self, io });
        try t.expectError(error.Canceled, leaving.cancel(io));
        try self.once(io);
    }

    fn waitThenLook(self: *State, io: Io, passed: *bool) Io.Cancelable!void {
        if (try self.barrier.wait(io)) return;
        passed.* = true;
        try io.checkCancel();
    }

    /// The round is complete before the cancel is asked for, so the wait has succeeded whichever its task sees
    /// first; the cancel is there at the next cancellation point or was never delivered.
    fn cancelAfter(self: *State, io: Io) !void {
        self.barrier = .init(.literal(2));
        var passed = false;
        var other = try io.concurrent(waitThenLook, .{ self, io, &passed });
        const completed = try self.barrier.wait(io);
        // glint-ignore: Z026 -- either result is right here; what the wait gave is what is tested
        other.cancel(io) catch {};
        try t.expect(completed == passed);
    }

    /// Two of three: the wait gives up at its deadline, and the round it left takes all three.
    fn timeout(self: *State, io: Io) !void {
        const left: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(10), .clock = .awake } };
        try t.expectError(error.Timeout, self.barrier.waitTimeout(io, left));
        try self.once(io);
    }
};

const scenarios = .{ State.once, State.twice, State.crowd, State.cancel, State.cancelAfter, State.timeout };

test "barrier: every round waits for all and names one, and a cancel or a timeout leaves no arrival, under seeded yields and spurious wakes" {
    for (0..8) |seed| {
        inline for (scenarios) |run| {
            const sim = try shake.Sim.init(t.allocator, .{ .executor = .threads, .seed = seed, .yield_per_million = 250000, .spurious_wake_per_million = 300000 });
            defer sim.deinit();
            var state: State = .{};
            try t.expectEqual(shake.Sim.Outcome.finished, sim.run(run, .{ &state, sim.io() }));
        }
    }
}

fn searched(comptime run: fn (*State, Io) anyerror!void) fn (void, *shake.Case) anyerror!void {
    return struct {
        fn body(_: void, c: *shake.Case) anyerror!void {
            const sim = try c.sim(.{ .executor = .threads });
            var state: State = .{};
            switch (sim.run(run, .{ &state, sim.io() })) {
                .finished => {},
                .failed => |err| return err,
                else => return error.Unfinished,
            }
        }
    }.body;
}

test "barrier: one round, and a cancel beside its completion, end clean in every order within the bound" {
    inline for (.{ State.once, State.cancelAfter }) |run| {
        const result = try shake.explore(t.allocator, {}, searched(run), .{ .spurious_wakes = 1 });
        try t.expect(result.complete);
    }
}

const Rounds = struct {
    const count = 500;
    barrier: a.Barrier = .init(.literal(4)),
    /// Plain memory, written by one task each round and read by all in the next: the barrier alone orders them.
    total: u64 = 0,
    wrong: std.atomic.Value(bool) = .init(false),

    fn work(self: *Rounds, io: Io) Io.Cancelable!void {
        for (0..count) |i| {
            if (self.total != i) self.wrong.store(true, .monotonic);
            if (try self.barrier.wait(io)) self.total += 1;
            _ = try self.barrier.wait(io);
        }
    }
};

test "barrier: threads that take turns at plain memory by its rounds see every step" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var state: Rounds = .{};
    var group: Io.Group = .init;
    defer group.cancel(t.io);
    for (0..4) |_| try group.concurrent(t.io, Rounds.work, .{ &state, t.io });
    try group.await(t.io);
    try t.expect(!state.wrong.load(.monotonic));
    try t.expectEqual(@as(u64, Rounds.count), state.total);
}
