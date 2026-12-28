//! Work in steps: each task writes its own cell from what its neighbours held in the step before, and none
//! begins a step until all have finished the last.
const std = @import("std");
const aegis = @import("aegis");

const tasks = 4;
const steps = 3;

const Ring = struct {
    /// The cells of this step and of the next, exchanged between steps by the one task the barrier names.
    now: [tasks]u32 = .{ 1, 0, 0, 0 },
    next: [tasks]u32 = @splat(0),
    met: aegis.Barrier = .init(.literal(tasks)),

    fn work(self: *Ring, io: std.Io, mine: usize) std.Io.Cancelable!void {
        for (0..steps) |_| {
            self.next[mine] = self.now[(mine + tasks - 1) % tasks];
            if (try self.met.wait(io)) self.now = self.next;
            _ = try self.met.wait(io); // the exchange is over
        }
    }
};

pub fn main(init: std.process.Init) !void {
    var ring: Ring = .{};
    var group: std.Io.Group = .init;
    defer group.cancel(init.io);
    for (0..tasks) |i| try group.concurrent(init.io, Ring.work, .{ &ring, init.io, i });
    try group.await(init.io);
    aegis.assert.invariant(ring.now[steps] == 1, "the one went three places round");
}
