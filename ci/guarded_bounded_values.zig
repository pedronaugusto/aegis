//! Portable pure ownership/bounds profiles, separate from host Io execution.
const std = @import("std");
const builtin = @import("builtin");
const a = @import("aegis");
fn cleanup(_: *u64) void {}
comptime {
    if (builtin.optimize != .debug) {
        std.debug.assert(@sizeOf(a.InitContext) == 0);
        std.debug.assert(@sizeOf(a.Order(&.{.{ .name = "root" }}).Context) == 0);
    }
    if (builtin.optimize == .fast or builtin.optimize == .small) {
        std.debug.assert(@sizeOf(a.Confined(u64)) == @sizeOf(u64));
        // ReleaseSafe keeps an owner's live flag, as Debug does.
        std.debug.assert(@sizeOf(a.own.Owned(u64, cleanup)) == @sizeOf(u64));
        std.debug.assert(@alignOf(a.own.Owned(u64, cleanup)) == @alignOf(u64));
    }
}
export fn pure(seed: u64) u64 {
    var array: a.bounded.Array(u64, 3) = .init;
    var queue: a.bounded.Ring(u64, 3) = .init;
    var input = seed;
    array.append(seed) catch return 0;
    array.appendFrom(&input) catch return 0;
    queue.push(seed) catch return 0;
    queue.pushFrom(&input) catch return 0;
    var output = queue.pop() orelse return 0;
    queue.popInto(&output) catch return 0;
    var budget = a.bounded.Budget(u64).init(seed);
    var reservation = budget.reserve(seed) catch return 0;
    reservation.release();
    var owner = a.own.Owned(u64, cleanup).init(output);
    owner.take(&output);
    var memory: [256]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    var text: a.bounded.List(u8) = .init(fixed.allocator(), 32);
    text.append('v') catch return 0;
    text.print("{d}", .{seed}) catch return 0;
    const owned = text.toOwnedSlice() catch return 0;
    output +%= owned.len;
    var confined = a.Confined(u64).init(@fromBackingInt(@intCast(1)), output);
    return confined.value(@fromBackingInt(@intCast(1))).*;
}
