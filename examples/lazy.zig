//! A lookup table computed on first use from nothing but its inputs: `Once` for a leaf
//! initializer, with no task context and only the initializer's own errors.
const std = @import("std");
const aegis = @import("aegis");

const Squares = struct { values: [16]u32 };
const Calls = aegis.units.Count(Squares, u32);
const Total = aegis.units.Count(struct {}, u32);

fn compute(calls: *aegis.Atomic(Calls), table: *Squares) void {
    _ = calls.fetchAdd(.fromRaw(1), .monotonic) catch aegis.assert.never("four callers never fill a u32");
    for (&table.values, 0..) |*value, i| value.* = @intCast(i * i);
}

fn worker(io: std.Io, squares: *aegis.Lazy(Squares), calls: *aegis.Atomic(Calls), sum: *aegis.Atomic(Total)) void {
    // An infallible initializer: no error, and a const view, as `Squares` has no lock of its own.
    const table: *const Squares = squares.getOrInit(io, calls, compute);
    _ = sum.fetchAdd(.fromRaw(table.values[15]), .monotonic) catch aegis.assert.never("four small squares never fill a u32");
}

pub fn main(init: std.process.Init) !void {
    var squares = aegis.Lazy(Squares).init();
    var calls: aegis.Atomic(Calls) = .init(.fromRaw(0));
    var sum: aegis.Atomic(Total) = .init(.fromRaw(0));
    var group: std.Io.Group = .init;
    defer group.cancel(init.io);
    for (0..4) |_| try group.concurrent(init.io, worker, .{ init.io, &squares, &calls, &sum });
    try group.await(init.io);
    aegis.assert.invariant(calls.load(.monotonic).eql(.fromRaw(1)), "computed exactly once, whoever came first");
    aegis.assert.invariant(sum.load(.monotonic).eql(.fromRaw(4 * 225)), "every caller saw the finished table");
}
