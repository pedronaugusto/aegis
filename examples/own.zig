//! A file descriptor that must be closed: an owner with one static cleanup, handed on
//! explicitly.
const aegis = @import("aegis");

const own = aegis.own;
var closed: u32 = 0;

fn close(fd: *i32) void {
    fd.* = -1;
    closed += 1;
}

const Descriptor = own.Owned(i32, close);

pub fn main() !void {
    var file = Descriptor.init(3);
    aegis.assert.invariant(file.borrow().* == 3, "borrowed in place");

    // Ownership moves into disjoint storage; the source owes nothing after.
    var kept: Descriptor = undefined;
    file.moveInto(&kept);
    kept.deinit();
    aegis.assert.invariant(closed == 1, "closed once, by the owner that had it");
}
