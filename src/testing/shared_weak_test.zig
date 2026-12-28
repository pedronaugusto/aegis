//! Weak handles: what they keep, what they give, and an upgrade that races the last release.
const std = @import("std");
const builtin = @import("builtin");
const shake = @import("shakedown");
const a = @import("../root.zig");
const Io = std.Io;
const t = std.testing;

/// Counts its cleanups and says whether it was cleaned.
const Payload = struct {
    value: u32,
    cleaned: *std.atomic.Value(u32),
    fn drop(self: *Payload) void {
        self.value = 0;
        _ = self.cleaned.fetchAdd(1, .monotonic);
    }
};
const Held = a.SharedWeak(Payload, Payload.drop);

test "a weak handle gives the value while one is held, and null once the last was given up" {
    var blocks: shake.alloc.Counting = .init(t.allocator);
    var cleaned: std.atomic.Value(u32) = .init(0);
    var owner = try Held.create(blocks.allocator(), .{ .value = 7, .cleaned = &cleaned });
    var weak = owner.downgrade();
    var other = weak.retain();
    var again = weak.upgrade().?;
    try t.expectEqual(owner.get(), again.get());
    owner.release();
    try t.expectEqual(@as(u32, 0), cleaned.load(.monotonic));
    try t.expectEqual(@as(u32, 7), again.get().value);
    again.release();
    // The value is cleaned with the last handle, its memory freed with the last weak one.
    try t.expectEqual(@as(u32, 1), cleaned.load(.monotonic));
    try t.expect(weak.upgrade() == null and other.upgrade() == null);
    weak.release();
    try t.expectEqual(@as(u64, 0), blocks.frees);
    other.release();
    try t.expectEqual(@as(u64, 1), blocks.frees);
    try t.expectEqual(@as(usize, 0), blocks.live_bytes);
    try t.expectEqual(@as(u32, 1), cleaned.load(.monotonic));
}

test "with no weak handle left the last release frees the block, by cleanup or by handing the value over" {
    var blocks: shake.alloc.Counting = .init(t.allocator);
    var cleaned: std.atomic.Value(u32) = .init(0);
    var owner = try Held.create(blocks.allocator(), .{ .value = 1, .cleaned = &cleaned });
    var weak = owner.downgrade();
    weak.release();
    owner.release();
    try t.expectEqual(@as(u64, 1), blocks.frees);
    var source: Payload = .{ .value = 2, .cleaned = &cleaned };
    var taken = try Held.createFrom(blocks.allocator(), &source);
    var second = taken.retain();
    var out: Payload = undefined;
    var watching = taken.downgrade();
    try t.expect(!second.releaseInto(&out));
    try t.expect(taken.releaseInto(&out));
    try t.expectEqual(@as(u32, 2), out.value);
    try t.expect(watching.upgrade() == null);
    watching.release();
    try t.expectEqual(@as(u32, 1), cleaned.load(.monotonic));
    try t.expectEqual(@as(usize, 0), blocks.live_bytes);
}

fn build(late: bool, payload: *Payload) error{Late}!void {
    payload.value = 0x5a5a5a5a;
    if (late) return error.Late;
}

fn allocating(gpa: std.mem.Allocator) !void {
    var cleaned: std.atomic.Value(u32) = .init(0);
    var source: Payload = .{ .value = 3, .cleaned = &cleaned };
    var owner = Held.createFrom(gpa, &source) catch |err| {
        try t.expectEqual(@as(u32, 3), source.value);
        return err;
    };
    owner.release();
    try t.expectError(error.Late, Held.createInPlace(t.allocator, true, build));
}

test "a maker takes a literal as the type it names" {
    const Number = a.SharedWeak(u32, struct {
        fn drop(_: *u32) void {}
    }.drop);
    var owner = try Number.createInPlace(t.allocator, 5, struct {
        fn set(value: u32, data: *u32) void {
            data.* = value;
        }
    }.set);
    defer owner.release();
    try t.expectEqual(@as(u32, 5), owner.get().*);
}

test "a block that cannot be had leaves the source with its caller, and a failed maker leaves no block" {
    var no_resize = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(no_resize.allocator(), allocating, .{});
}

const Segment = struct {
    seen: *?*anyopaque,
    fn close(self: *Segment, io: Io) void {
        self.seen.* = io.userdata;
    }
};

test "the Io form cleans through the Io its last release passes" {
    var seen: ?*anyopaque = null;
    var owner = try a.SharedWeakIo(Segment, Segment.close).create(t.allocator, .{ .seen = &seen });
    var weak = owner.downgrade();
    defer weak.release();
    owner.release(t.io);
    try t.expectEqual(t.io.userdata, seen);
    try t.expect(weak.upgrade() == null);
}

/// One task gives the last handle up while another asks its weak one for it.
const Race = struct {
    owner: Held,
    weak: Held.Weak,
    whole: bool = true,

    fn leave(self: *Race, io: Io) Io.Cancelable!void {
        try io.checkCancel(); // where the schedule can switch, before the release and after it
        self.owner.release();
        try io.checkCancel();
    }
    fn ask(self: *Race, io: Io) Io.Cancelable!void {
        try io.checkCancel();
        if (self.weak.upgrade()) |handle| {
            var held = handle;
            defer held.release();
            try io.checkCancel();
            self.whole = held.get().value == 7;
        }
        try io.checkCancel();
        self.weak.release();
    }
    fn main(self: *Race, io: Io) !void {
        var leaving = try io.concurrent(leave, .{ self, io });
        var asking = try io.concurrent(ask, .{ self, io });
        try leaving.await(io);
        try asking.await(io);
    }
};

fn race(_: void, case: *shake.Case) anyerror!void {
    const sim = try case.sim(.{ .executor = .threads });
    var blocks: shake.alloc.Counting = .init(t.allocator);
    var cleaned: std.atomic.Value(u32) = .init(0);
    const owner = try Held.create(blocks.allocator(), .{ .value = 7, .cleaned = &cleaned });
    var state: Race = .{ .owner = owner, .weak = owner.downgrade() };
    switch (sim.run(Race.main, .{ &state, sim.io() })) {
        .finished => {},
        .failed => |err| return err,
        else => return error.Unfinished,
    }
    // Whoever got a handle saw the whole value, and it was cleaned once and freed once.
    try t.expect(state.whole);
    try t.expectEqual(@as(u32, 1), cleaned.load(.monotonic));
    try t.expectEqual(@as(u64, 1), blocks.frees);
    try t.expectEqual(@as(usize, 0), blocks.live_bytes);
}

test "an upgrade beside the last release gives a whole value or none, in every order of the two" {
    const searched = try shake.explore(t.allocator, {}, race, .{});
    try t.expect(searched.complete);
}

const Churn = struct {
    weak: Held.Weak,
    fn worker(self: *Churn) void {
        for (0..2000) |_| {
            var held = self.weak.upgrade() orelse return;
            std.debug.assert(held.get().value == 7);
            var second = held.retain();
            held.release();
            var weak = second.downgrade();
            second.release();
            weak.release();
        }
    }
};

test "threads that upgrade, retain and release end with one cleanup and no block" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var blocks: shake.alloc.Counting = .init(t.allocator);
    var cleaned: std.atomic.Value(u32) = .init(0);
    var owner = try Held.create(blocks.allocator(), .{ .value = 7, .cleaned = &cleaned });
    var state: Churn = .{ .weak = owner.downgrade() };
    var threads: [4]std.Thread = undefined;
    var started: usize = 0;
    defer for (threads[0..started]) |thread| thread.join();
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Churn.worker, .{&state});
        started += 1;
    }
    owner.release();
    for (threads[0..started]) |thread| thread.join();
    started = 0;
    state.weak.release();
    try t.expectEqual(@as(u32, 1), cleaned.load(.monotonic));
    try t.expectEqual(@as(usize, 0), blocks.live_bytes);
}
