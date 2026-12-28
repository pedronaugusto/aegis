//! The moves inside an initialized prefix that a fixed and an allocated list share: a gap opened for an
//! entry, a gap closed after one. The caller checked the index and the room.
const std = @import("std");
const move = @import("../move.zig");

/// Moves the entries from `index` up by one, so `storage[index]` takes a new one. `storage` holds more
/// than `used`.
pub fn open(comptime T: type, storage: []T, used: usize, index: usize) void {
    if (comptime move.declares(T)) {
        var i = used;
        while (i > index) : (i -= 1) move.into(T, &storage[i - 1], &storage[i]);
    } else {
        @memmove(storage[index + 1 .. used + 1], storage[index..used]);
    }
}

/// Moves the entries after `index` down by one, over the entry that was taken out of `storage[index]`.
pub fn close(comptime T: type, storage: []T, used: usize, index: usize) void {
    if (comptime move.declares(T)) {
        for (index + 1..used) |i| move.into(T, &storage[i], &storage[i - 1]);
    } else {
        @memmove(storage[index .. used - 1], storage[index + 1 .. used]);
    }
}

test "a gap opens and closes at each place, the entries around it in order" {
    for (0..4) |index| {
        var storage: [4]u16 = .{ 1, 2, 3, 0 };
        open(u16, &storage, 3, index);
        storage[index] = 9;
        var expected: [4]u16 = undefined;
        for (&expected, 0..) |*entry, i| entry.* = if (i < index) @intCast(i + 1) else if (i == index) 9 else @intCast(i);
        try std.testing.expectEqualSlices(u16, &expected, &storage);
        close(u16, &storage, 4, index);
        try std.testing.expectEqualSlices(u16, &.{ 1, 2, 3 }, storage[0..3]);
    }
}
