const std = @import("std");
const shake = @import("shakedown");
const b = @import("../bounded.zig");
const own = @import("../own.zig");
const t = std.testing;
fn noop(_: *u32) void {}

test "A7 array prefix boundary and destination conservation" {
    var a: b.Array(u32, 2) = .init;
    var v: u32 = 7;
    try a.appendFrom(&v);
    v = 8;
    try a.appendFrom(&v);
    v = 9;
    try t.expectError(error.Full, a.appendFrom(&v));
    try t.expectEqual(@as(u32, 9), v);
    try t.expectError(error.OutOfBounds, a.at(2));
    try a.popInto(&v);
    try t.expectEqual(@as(u32, 8), v);
    a.clear(noop);
    try t.expectError(error.Empty, a.popInto(&v));
    try t.expectEqual(@as(u32, 8), v);
    var zero: b.Array(u32, 0) = .init;
    try t.expectError(error.Full, zero.appendFrom(&v));
    try t.expectError(error.Empty, zero.popInto(&v));
}
test "A7 values go in and out of an array and a buffer by copy, last in first out, refused when full and null when empty" {
    var a: b.Array(u32, 2) = .init;
    var storage: [2]u32 = undefined;
    var buffer = b.Buffer(u32).initBuffer(&storage);
    inline for (.{ &a, &buffer }) |list| {
        try t.expectEqual(@as(?u32, null), list.pop());
        try list.append(7);
        try list.append(8);
        try t.expectError(error.Full, list.append(9));
        try t.expectEqualSlices(u32, &.{ 7, 8 }, list.items());
        try t.expectEqual(@as(?u32, 8), list.pop());
        try list.append(9);
        try t.expectEqual(@as(?u32, 9), list.pop());
        try t.expectEqual(@as(?u32, 7), list.pop());
        try t.expectEqual(@as(?u32, null), list.pop());
    }
    var zero: b.Array(u32, 0) = .init;
    try t.expectError(error.Full, zero.append(1));
    try t.expectEqual(@as(?u32, null), zero.pop());
}
/// One queue by value and the same one by pointer, in both rings, each against the oracle.
fn fifo(_: void, c: *shake.Case) anyerror!void {
    var storage: [2][3]u32 = undefined;
    var fixed: [2]b.Ring(u32, 3) = @splat(.init);
    var dynamic: [2]b.RingBuffer(u32) = .{ try .initBuffer(&storage[0]), try .initBuffer(&storage[1]) };
    var oracle: std.ArrayList(u32) = .empty;
    defer oracle.deinit(t.allocator);
    for (0..256) |_| {
        const value = shake.gen.int(c.source, u32);
        const action = shake.gen.intRange(c.source, u8, 0, 3);
        const full = oracle.items.len == 3;
        const head: ?u32 = if (oracle.items.len == 0) null else oracle.items[0];
        inline for (.{ &fixed, &dynamic }) |pair| {
            const by_value = &pair[0];
            const by_pointer = &pair[1];
            var given = value;
            var out: u32 = 0;
            switch (action) {
                0 => if (full) {
                    try t.expectError(error.Full, by_value.push(value));
                    try t.expectError(error.Full, by_pointer.pushFrom(&given));
                } else {
                    try by_value.push(value);
                    try by_pointer.pushFrom(&given);
                },
                1 => {
                    try t.expectEqual(head, by_value.pop());
                    if (head) |expected| {
                        try by_pointer.popInto(&out);
                        try t.expectEqual(expected, out);
                    } else try t.expectError(error.Empty, by_pointer.popInto(&out));
                },
                2 => {
                    try t.expectEqual(if (full) head else null, by_value.overwrite(value));
                    try t.expectEqual(full, by_pointer.overwriteFrom(&given, &out));
                    try t.expectEqual(if (full) head.? else 0, out);
                },
                else => {},
            }
        }
        if ((action == 1 and head != null) or (action == 2 and full)) _ = oracle.orderedRemove(0);
        if (action == 2 or (action == 0 and !full)) try oracle.append(t.allocator, value);
        inline for (.{ &fixed, &dynamic }) |pair| for (pair) |*q| {
            try t.expectEqual(oracle.items.len, q.len());
            if (oracle.items.len == 0) try t.expectError(error.Empty, q.peek()) else try t.expectEqual(oracle.items[0], (try q.peek()).*);
        };
    }
}
test "A7 queue arbitrary capacity wrap and overwrite independent FIFO oracle" {
    try shake.check(t.allocator, {}, fifo, .{ .cases = 256, .seed = 0xa7 });
    var one: b.Ring(u32, 1) = .init;
    try t.expectEqual(@as(?u32, null), one.overwrite(1));
    try t.expectEqual(@as(?u32, 1), one.overwrite(2));
    try t.expectEqual(@as(?u32, 2), one.pop());
    try t.expectEqual(@as(?u32, null), one.pop());
}
test "A7 reservations transfer reap rollback and permanent consumption" {
    var bytes = b.Budget(u8).init(255);
    var jobs = b.Budget(u8).init(0);
    var charge = try bytes.reserve(254);
    if (jobs.reserve(1)) |_| return error.ExpectedLimit else |err| {
        try t.expectEqual(error.LimitExceeded, err);
        charge.release();
    }
    try t.expectEqual(@as(u8, 255), bytes.remaining());
    charge = try bytes.reserve(254);
    try t.expectError(error.LimitExceeded, bytes.reserve(2));
    var transferred: b.Budget(u8).Reservation = undefined;
    charge.moveInto(&transferred);
    try bytes.consume(1);
    transferred.release();
    try t.expectEqual(@as(u8, 254), bytes.remaining());
    // A reservation consumed keeps its charge: the work it reserved was done.
    var done = try bytes.reserve(4);
    done.consume();
    try t.expectEqual(@as(u8, 250), bytes.remaining());
    try t.expectEqual(@as(u8, 5), bytes.charged());
    try t.expectError(error.LimitExceeded, b.Limit(u8).init(0).check(1));
    try b.Limit(u8).init(0).check(0);
}
test "A7 a budget is settled once each reservation is released or consumed; one dropped leaves it open in Debug" {
    const debug = @import("builtin").optimize == .debug;
    var budget = b.Budget(u8).init(10);
    try t.expect(budget.settled());
    var first = try budget.reserve(2);
    var kept = try budget.reserveKeeping(2, 1);
    try t.expectEqual(!debug, budget.settled());
    var moved: b.Budget(u8).Reservation = undefined;
    first.moveInto(&moved);
    try t.expectEqual(!debug, budget.settled());
    moved.release();
    kept.consume();
    try t.expect(budget.settled());
    var dropped = try budget.reserve(1);
    _ = &dropped;
    try t.expectEqual(!debug, budget.settled());
}
const Resource = struct {
    gpa: std.mem.Allocator,
    bytes: []u8,
    cleaned: *usize,
    fn deinit(self: *Resource) void {
        self.gpa.free(self.bytes);
        self.cleaned.* += 1;
        self.* = undefined;
    }
};
fn construction(gpa: std.mem.Allocator) !void {
    var cleaned: usize = 0;
    var resources = try b.Buffer(Resource).initAllocated(gpa, 1, 8);
    defer resources.deinit(Resource.deinit);
    var resource: Resource = .{ .gpa = gpa, .bytes = try gpa.alloc(u8, 16), .cleaned = &cleaned };
    resources.appendFrom(&resource) catch |err| {
        resource.deinit();
        return err;
    };
    const old_ptr = resources.items().ptr;
    resources.reserve(8) catch |err| {
        try t.expect(resources.items().ptr == old_ptr);
        try t.expectEqual(@as(usize, 1), resources.len());
        return err;
    };
    try t.expectEqual(@as(usize, 0), cleaned);
    resources.clear(Resource.deinit);
    try t.expectEqual(@as(usize, 1), cleaned);
}
test "A7 allocated capacity OOM preserves owners on NoResize" {
    var no_resize = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(no_resize.allocator(), construction, .{});
    var storage: [2]u32 = undefined;
    var buffer = b.Buffer(u32).initBuffer(&storage);
    try t.expectError(error.CapacityExceeded, buffer.reserve(3));
    var value: u32 = 1;
    try buffer.appendFrom(&value);
    value = 0;
    try buffer.popInto(&value);
    try t.expectEqual(@as(u32, 1), value);
}
fn owningFailure(gpa: std.mem.Allocator) !void {
    var cleaned: usize = 0;
    const O = own.Owned(Resource, Resource.deinit);
    var owner = O.init(.{ .gpa = gpa, .bytes = try gpa.alloc(u8, 32), .cleaned = &cleaned });
    errdefer owner.deinit();
    const auxiliary = try gpa.alloc(u8, 16);
    defer gpa.free(auxiliary);
    owner.borrowMut().bytes[0] = 42;
    var moved: O = undefined;
    owner.moveInto(&moved);
    try t.expectEqual(@as(u8, 42), moved.borrow().bytes[0]);
    var raw: Resource = undefined;
    moved.take(&raw);
    raw.deinit();
    try t.expectEqual(@as(usize, 1), cleaned);
}
test "A7 Owned allocation failure transfer and exactly one static cleanup" {
    var no_resize = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(no_resize.allocator(), owningFailure, .{});
}
test "A7 owning ring eviction cleanup happens outside the container" {
    var cleaned: usize = 0;
    var q: b.Ring(Resource, 1) = .init;
    defer q.deinit(Resource.deinit);
    var first: Resource = .{ .gpa = t.allocator, .bytes = try t.allocator.alloc(u8, 1), .cleaned = &cleaned };
    try q.pushFrom(&first);
    var second: Resource = .{ .gpa = t.allocator, .bytes = try t.allocator.alloc(u8, 1), .cleaned = &cleaned };
    var evicted: Resource = undefined;
    try t.expect(q.overwriteFrom(&second, &evicted));
    try t.expectEqual(@as(usize, 0), cleaned);
    evicted.deinit();
    q.clear(Resource.deinit);
    try t.expectEqual(@as(usize, 2), cleaned);
}
test "A7 MustUse take and documented acknowledgment discharge" {
    var outcome = own.MustUse(u32, "inspect outcome").init(7);
    defer outcome.deinit();
    var raw: u32 = undefined;
    outcome.take(&raw);
    try t.expectEqual(@as(u32, 7), raw);
    var ignored = own.MustUse(bool, "inspect flag").init(false);
    defer ignored.deinit();
    ignored.acknowledge("false result intentionally ignored by this fixture");
}

test "A7 containers explicitly move bound Owned values and retain cleanup identity" {
    const O = own.Owned(Resource, Resource.deinit);
    var cleaned: usize = 0;
    var queue: b.Ring(O, 2) = .init;
    defer queue.deinit(O.deinit);
    var owner = O.init(.{ .gpa = t.allocator, .bytes = try t.allocator.alloc(u8, 1), .cleaned = &cleaned });
    owner.borrowMut().bytes[0] = 42;
    try queue.pushFrom(&owner);
    try t.expectEqual(@as(u8, 42), (try queue.peek()).borrow().bytes[0]);
    var taken: O = undefined;
    try queue.popInto(&taken);
    try t.expectEqual(@as(u8, 42), taken.borrow().bytes[0]);
    var buffer = try b.Buffer(O).initAllocated(t.allocator, 1, 2);
    defer buffer.deinit(O.deinit);
    try buffer.appendFrom(&taken);
    try t.expectEqual(@as(u8, 42), buffer.items()[0].borrow().bytes[0]);
    try buffer.reserve(2);
    try t.expectEqual(@as(u8, 42), buffer.items()[0].borrow().bytes[0]);
    buffer.clear(O.deinit);
    try t.expectEqual(@as(usize, 1), cleaned);
}

fn ringConstruction(gpa: std.mem.Allocator) !void {
    const O = own.Owned(Resource, Resource.deinit);
    var cleaned: usize = 0;
    var queue = try b.RingBuffer(O).initAllocated(gpa, 2, 4);
    defer queue.deinit(O.deinit);
    for (0..2) |i| {
        var owner = O.init(.{ .gpa = gpa, .bytes = try gpa.alloc(u8, 1), .cleaned = &cleaned });
        owner.borrowMut().bytes[0] = @intCast(i); // safe: loop index is 0 or 1
        try queue.pushFrom(&owner);
    }
    var taken: O = undefined;
    try queue.popInto(&taken);
    taken.deinit();
    var next = O.init(.{ .gpa = gpa, .bytes = try gpa.alloc(u8, 1), .cleaned = &cleaned });
    next.borrowMut().bytes[0] = 2;
    try queue.pushFrom(&next);
    const first = (try queue.peek()).borrow().bytes.ptr;
    queue.reserve(4) catch |err| {
        try t.expect(first == (try queue.peek()).borrow().bytes.ptr);
        try t.expectEqual(@as(usize, 2), queue.len());
        return err;
    };
    try queue.popInto(&taken);
    try t.expectEqual(@as(u8, 1), taken.borrow().bytes[0]);
    taken.deinit();
    try queue.popInto(&taken);
    try t.expectEqual(@as(u8, 2), taken.borrow().bytes[0]);
    taken.deinit();
    try t.expectEqual(@as(usize, 3), cleaned);
}
test "A7 dynamic FIFO wrap growth ownership and every allocation failure" {
    var no_resize = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(no_resize.allocator(), ringConstruction, .{});
    var storage: [3]u32 = undefined;
    var queue = try b.RingBuffer(u32).initBuffer(&storage);
    defer queue.deinit(noop);
    try t.expectError(error.InvalidCapacity, b.RingBuffer(u32).initBuffer(&.{}));
    try t.expectError(error.CapacityExceeded, queue.reserve(4));
    try queue.push(3);
    try t.expectEqual(@as(?u32, 3), queue.pop());
}

const aegis = @import("../root.zig");
fn secretCleanup(value: *aegis.Secret([32]u8)) void {
    value.deinit();
}
fn bytesCleanup(value: *aegis.SecretBytes) void {
    // The test allocator is the one the owner was made with.
    value.deinit(t.allocator);
}
test "A7 Owned preserves nested secret transfer erasure and full-capacity cleanup" {
    const S = own.Owned(aegis.Secret([32]u8), secretCleanup);
    var secret = S.init(.init(@splat(42)));
    var moved: S = undefined;
    secret.moveInto(&moved);
    for (std.mem.asBytes(&secret.aegis_data)) |byte| try t.expectEqual(@as(u8, 0), byte);
    var raw: aegis.Secret([32]u8) = undefined;
    moved.take(&raw);
    for (std.mem.asBytes(&moved.aegis_data)) |byte| try t.expectEqual(@as(u8, 0), byte);
    raw.deinit();
    const B = own.Owned(aegis.SecretBytes, bytesCleanup);
    var bytes = B.init(try aegis.SecretBytes.init(t.allocator, 64));
    try bytes.borrowMut().replace("key");
    var final: B = undefined;
    bytes.moveInto(&final);
    for (std.mem.asBytes(&bytes.aegis_data)) |byte| try t.expectEqual(@as(u8, 0), byte);
    try t.expectEqual(@as(usize, 64), final.borrow().capacity());
    final.deinit();
}
