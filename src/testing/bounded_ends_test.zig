//! Lists changed at any index and rings used at both ends, each beside a plain list that says what they hold.
const std = @import("std");
const shake = @import("shakedown");
const b = @import("../bounded.zig");
const own = @import("../own.zig");
const t = std.testing;

fn nothing(_: *u32) void {}

/// A list by value and the same one by pointer, fixed and allocated, against std's list.
fn anywhere(_: void, c: *shake.Case) anyerror!void {
    const room = 5;
    var storage: [2][room]u32 = undefined;
    var fixed: [2]b.Array(u32, room) = @splat(.init);
    var dynamic: [2]b.Buffer(u32) = .{ .initBuffer(&storage[0]), .initBuffer(&storage[1]) };
    var oracle: std.ArrayList(u32) = .empty;
    defer oracle.deinit(t.allocator);
    for (0..128) |_| {
        const value = shake.gen.int(c.source, u32);
        const index = shake.gen.intRange(c.source, usize, 0, room + 1);
        const action = shake.gen.intRange(c.source, u8, 0, 3);
        const held = oracle.items;
        inline for (.{ &fixed, &dynamic }) |pair| {
            const by_value = &pair[0];
            const by_pointer = &pair[1];
            var given = value;
            var out: u32 = 77;
            switch (action) {
                0 => if (index > held.len or held.len == room) {
                    const refusal: anyerror = if (index > held.len) error.OutOfBounds else error.Full;
                    try t.expectError(refusal, by_value.insert(index, value));
                    try t.expectError(refusal, by_pointer.insertFrom(index, &given));
                } else {
                    try by_value.insert(index, value);
                    try by_pointer.insertFrom(index, &given);
                },
                1, 2 => if (index >= held.len) {
                    try t.expectError(error.OutOfBounds, if (action == 1) by_value.remove(index) else by_value.swapRemove(index));
                    try t.expectError(error.OutOfBounds, if (action == 1) by_pointer.removeInto(index, &out) else by_pointer.swapRemoveInto(index, &out));
                    try t.expectEqual(@as(u32, 77), out);
                } else {
                    try t.expectEqual(held[index], try if (action == 1) by_value.remove(index) else by_value.swapRemove(index));
                    try if (action == 1) by_pointer.removeInto(index, &out) else by_pointer.swapRemoveInto(index, &out);
                    try t.expectEqual(held[index], out);
                },
                else => for (pair) |*list| {
                    if (index > held.len) try t.expectError(error.OutOfBounds, list.truncate(index, nothing)) else try list.truncate(index, nothing);
                },
            }
        }
        switch (action) {
            0 => if (index <= held.len and held.len < room) try oracle.insert(t.allocator, index, value),
            1 => if (index < held.len) {
                _ = oracle.orderedRemove(index);
            },
            2 => if (index < held.len) {
                _ = oracle.swapRemove(index);
            },
            else => if (index <= held.len) oracle.shrinkRetainingCapacity(index),
        }
        inline for (.{ &fixed, &dynamic }) |pair| for (pair) |*list| try t.expectEqualSlices(u32, oracle.items, list.items());
    }
}

test "a list takes and gives an entry at any index, by value and by pointer, and refuses without change" {
    try shake.check(t.allocator, {}, anywhere, .{ .cases = 256, .seed = 0xa71 });
    var zero: b.Array(u32, 0) = .init;
    try t.expectError(error.Full, zero.insert(0, 1));
    try t.expectError(error.OutOfBounds, zero.insert(1, 1));
    try t.expectError(error.OutOfBounds, zero.remove(0));
    try t.expectError(error.OutOfBounds, zero.swapRemove(0));
    try zero.truncate(0, nothing);
    try t.expectError(error.OutOfBounds, zero.truncate(1, nothing));
}

/// Both ends of both rings, by value and by pointer, against std's list.
fn bothEnds(_: void, c: *shake.Case) anyerror!void {
    var storage: [2][3]u32 = undefined;
    var fixed: [2]b.Ring(u32, 3) = @splat(.init);
    var dynamic: [2]b.RingBuffer(u32) = .{ try .initBuffer(&storage[0]), try .initBuffer(&storage[1]) };
    var oracle: std.ArrayList(u32) = .empty;
    defer oracle.deinit(t.allocator);
    for (0..128) |_| {
        const value = shake.gen.int(c.source, u32);
        const front = shake.gen.boolean(c.source);
        const pushing = shake.gen.boolean(c.source);
        const held = oracle.items;
        const leaving: ?u32 = if (held.len == 0) null else if (front) held[0] else held[held.len - 1];
        inline for (.{ &fixed, &dynamic }) |pair| {
            var given = value;
            var out: u32 = 77;
            if (pushing) {
                const by_value = if (front) pair[0].pushFront(value) else pair[0].push(value);
                const by_pointer = if (front) pair[1].pushFrontFrom(&given) else pair[1].pushFrom(&given);
                if (held.len == 3) {
                    try t.expectError(error.Full, by_value);
                    try t.expectError(error.Full, by_pointer);
                } else {
                    try by_value;
                    try by_pointer;
                }
            } else {
                try t.expectEqual(leaving, if (front) pair[0].pop() else pair[0].popBack());
                const by_pointer = if (front) pair[1].popInto(&out) else pair[1].popBackInto(&out);
                if (leaving) |expected| {
                    try by_pointer;
                    try t.expectEqual(expected, out);
                } else try t.expectError(error.Empty, by_pointer);
            }
        }
        if (pushing) {
            if (held.len < 3) try oracle.insert(t.allocator, if (front) 0 else held.len, value);
        } else if (held.len != 0) _ = oracle.orderedRemove(if (front) 0 else held.len - 1);
        inline for (.{ &fixed, &dynamic }) |pair| for (pair) |*ring| try expectHolds(ring, oracle.items);
    }
}

fn expectHolds(ring: anytype, expected: []const u32) !void {
    try t.expectEqual(expected.len, ring.len());
    var walk = ring.iterator();
    var reading = ring.constIterator();
    for (expected, 0..) |value, offset| {
        try t.expectEqual(value, (try ring.at(offset)).*);
        try t.expectEqual(value, walk.next().?.*);
        try t.expectEqual(value, reading.next().?.*);
    }
    try t.expect(walk.next() == null and reading.next() == null);
    try t.expectError(error.OutOfBounds, ring.at(expected.len));
    if (expected.len == 0) try t.expectError(error.Empty, ring.peekBack()) else try t.expectEqual(expected[expected.len - 1], (try ring.peekBack()).*);
}

test "a ring pushes and pops at both ends and walks from head to tail" {
    try shake.check(t.allocator, {}, bothEnds, .{ .cases = 256, .seed = 0xa72 });
    var one: b.Ring(u32, 1) = .init;
    try one.pushFront(1);
    try t.expectError(error.Full, one.pushFront(2));
    var walk = one.iterator();
    walk.next().?.* = 5; // the walk of a mutable ring gives the entries themselves
    try t.expectEqual(@as(?u32, 5), one.popBack());
    try t.expectEqual(@as(?u32, null), one.popBack());
}

/// Counts what it cleaned, and is bound to its address once used, as every owner is in Debug.
const Tally = struct {
    id: u32,
    cleaned: *u32,
    fn drop(self: *Tally) void {
        self.cleaned.* += 1;
    }
};
const Owner = own.Owned(Tally, Tally.drop);

fn expectOwners(list: anytype, ids: []const u32) !void {
    try t.expectEqual(ids.len, list.len());
    for (list.items(), ids) |*owner, id| try t.expectEqual(id, owner.borrow().id);
}

test "an entry that moves itself is moved by its own move at every index, and cleaned once" {
    var cleaned: u32 = 0;
    var fixed: b.Array(Owner, 4) = .init;
    var dynamic = try b.Buffer(Owner).initAllocated(t.allocator, 4, 4);
    defer dynamic.deinit(Owner.deinit);
    inline for (.{ &fixed, &dynamic }) |list| {
        cleaned = 0;
        for ([_]u32{ 3, 2, 1 }) |id| {
            var owner = Owner.init(.{ .id = id, .cleaned = &cleaned });
            try list.insertFrom(0, &owner);
        }
        var late = Owner.init(.{ .id = 9, .cleaned = &cleaned });
        try list.insertFrom(1, &late);
        try expectOwners(list, &.{ 1, 9, 2, 3 });
        var out: Owner = undefined;
        try list.removeInto(1, &out);
        try t.expectEqual(@as(u32, 9), out.borrow().id);
        out.deinit();
        try expectOwners(list, &.{ 1, 2, 3 });
        try list.swapRemoveInto(0, &out);
        out.deinit();
        try expectOwners(list, &.{ 3, 2 });
        // The last one, whose place no other takes.
        try list.swapRemoveInto(1, &out);
        out.deinit();
        try expectOwners(list, &.{3});
        try t.expectEqual(@as(u32, 3), cleaned);
        try list.truncate(0, Owner.deinit);
        try t.expectEqual(@as(u32, 4), cleaned);
    }
    var ring: b.Ring(Owner, 2) = .init;
    defer ring.deinit(Owner.deinit);
    for ([_]u32{ 1, 2 }) |id| {
        var owner = Owner.init(.{ .id = id, .cleaned = &cleaned });
        try ring.pushFrontFrom(&owner);
    }
    var tail: Owner = undefined;
    try ring.popBackInto(&tail);
    defer tail.deinit();
    try t.expectEqual(@as(u32, 1), tail.borrow().id);
}
