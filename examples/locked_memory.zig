//! A session's keys in memory that is never written to swap: locked once, for all of them, and erased
//! before it goes back.
const std = @import("std");
const aegis = @import("aegis");

const LockedMemory = aegis.secret.LockedMemory;

pub fn main() !void {
    // Memory is left out of core dumps too where the system can do that, which not every one can: asking
    // for it elsewhere does not compile, so what the program gets is written here.
    var locked = LockedMemory.init(.literal("4KiB"), .{ .undumped = LockedMemory.can_be_undumped }) catch |err| switch (err) {
        // A process may lock only so much. There is no unlocked fallback: what to do is said here.
        error.LockedMemoryLimitExceeded, error.PermissionDenied => return std.debug.print("raise the limit on locked memory\n", .{}),
        else => return err,
    };
    defer locked.deinit(); // erases every byte

    // The owners are the usual ones, placed by a region over the locked bytes.
    var region: aegis.Region = .fixed(locked.memory());
    defer region.deinit();
    const key = try region.create(aegis.Secret([32]u8));
    key.* = .init(@splat(7));
    defer key.deinit();
    const gpa = region.allocator();
    var phrase = try aegis.SecretBytes.init(gpa, 64);
    defer phrase.deinit(gpa);
    try phrase.replace("correct horse");
    aegis.assert.invariant(key.expose()[0] == 7 and phrase.len() == 13, "used as anywhere else");
}
