//! A connection's outgoing queue and its byte budget: fixed capacity, explicit failure when
//! full, and admission that can never pass its maximum.
const std = @import("std");
const aegis = @import("aegis");

const bounded = aegis.bounded;
const Frame = struct { id: u32, len: u32 };

fn forget(_: *u32) void {}
fn nothing(_: *u8) void {}

/// The frame that is due first comes out first.
const Due = struct {
    pub fn compare(_: Due, a: *const Frame, b: *const Frame) std.math.Order {
        return std.math.order(a.id, b.id);
    }
};

pub fn main(init: std.process.Init) !void {
    var outgoing: bounded.Ring(Frame, 2) = .init;
    try outgoing.push(.{ .id = 1, .len = 100 });
    try outgoing.push(.{ .id = 2, .len = 200 });
    // Full is an answer, never a silent overwrite; `overwrite` says it pushes one out, and returns it.
    if (outgoing.push(.{ .id = 3, .len = 300 })) |_| unreachable else |err| aegis.assert.invariant(err == error.Full, "a full queue refuses");
    aegis.assert.invariant(outgoing.overwrite(.{ .id = 3, .len = 300 }).?.id == 1, "the oldest made room");
    const sent = outgoing.pop().?;
    aegis.assert.invariant(sent.id == 2, "first in, first out");
    // A frame that could not be sent goes back in front of the others.
    try outgoing.pushFront(sent);
    var waiting = outgoing.constIterator();
    aegis.assert.invariant(waiting.next().?.id == 2 and waiting.next().?.id == 3, "next out, then the rest in order");

    // Bytes in flight: an allocation is charged before it is made, released if it fails,
    // consumed once it succeeds.
    var in_flight = bounded.Budget(u32).init(1024);
    var charge = try in_flight.reserve(600);
    charge.consume();
    // Ordinary work leaves 100 bytes for the control path (a cancel must still get through).
    if (in_flight.reserveKeeping(400, 100)) |_| unreachable else |err| aegis.assert.invariant(err == error.LimitExceeded, "ordinary work cannot take the kept room");
    var cancel = try in_flight.reserve(100);
    // A reservation is released once, so it moves: in by pointer, where a copy does not compile.
    var admitted: bounded.Array(bounded.Budget(u32).Reservation, 2) = .init;
    try admitted.appendFrom(&cancel);
    defer admitted.deinit(bounded.Budget(u32).Reservation.release);
    aegis.assert.invariant(in_flight.remaining() == 324, "the budget never holds more than its maximum");

    // At most two peers, each with its count, and no allocator. A third is an error, a second insert too.
    var peers: bounded.Map([]const u8, u32, 2, std.hash_map.StringContext) = .init;
    (try peers.getOrInsert("ada", 0)).* += 1;
    (try peers.getOrInsert("ada", 0)).* += 1;
    try peers.insert("ben", 1);
    if (peers.insert("cy", 1)) |_| unreachable else |err| aegis.assert.invariant(err == error.Full, "two and no more");
    aegis.assert.invariant(peers.get("ada").?.* == 2 and peers.remove("ben").? == 1, "found by its key");

    // The next one due is always the next one out.
    var due: bounded.PriorityQueue(Frame, 4, Due) = .init;
    for ([_]u32{ 9, 4, 6 }) |id| try due.push(.{ .id = id, .len = 0 });
    aegis.assert.invariant(due.pop().?.id == 4 and (try due.peek()).id == 6, "the least first");

    // A growable array with a hard ceiling, its storage the caller's.
    var storage: [4]u32 = undefined;
    var ids = bounded.Buffer(u32).initBuffer(&storage);
    defer ids.deinit(forget);
    for (0..4) |i| try ids.append(@intCast(i));
    aegis.assert.invariant(ids.isFull() and ids.items()[3] == 3, "four in four");
    // One that grows by itself, in steps, and never past 64 bytes: a line goes in whole or not at all.
    var line: bounded.List(u8) = .init(init.gpa, 64);
    defer line.deinit(nothing);
    try line.appendSlice("sent ");
    try line.print("{d} frames", .{3});
    if (line.appendSlice(&@as([64]u8, @splat('.')))) |_| unreachable else |err| aegis.assert.invariant(err == error.Full, "64 and no more");
    // Its bytes handed on as the caller's own slice.
    const text = try line.toOwnedSlice();
    defer init.gpa.free(text);
    aegis.assert.invariant(std.mem.eql(u8, text, "sent 3 frames") and line.len() == 0, "the whole line, and an empty list");
    // Out of the middle: `remove` keeps the order, `swapRemove` moves only the last one.
    const second = try ids.remove(1);
    aegis.assert.invariant(second == 1 and try ids.swapRemove(0) == 0 and ids.items()[0] == 3, "3 and 2 are left");
}
