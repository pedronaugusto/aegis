//! A prefix over memory the caller states, allocated or the caller's own.
const std = @import("std");
const growth = @import("growth.zig");
const move = @import("../move.zig");
const prefix = @import("prefix.zig");
const copied = prefix.copied;

/// Explicit caller-backed or allocated prefix with an immutable finite growth ceiling.
/// Allocated storage retains gpa; caller-backed reserve refuses growth. Values go in and out as an `Array`'s do.
/// What adds entries takes the room there is, and `Full` past it changes nothing; `List` grows by itself.
pub fn Buffer(comptime T: type) type {
    return struct {
        const Self = @This();
        /// Private: backing extent, initialized only through used.
        aegis_storage: []T,
        /// Private: nonnull only for allocated ownership.
        aegis_gpa: ?std.mem.Allocator,
        /// Private: finite growth ceiling.
        aegis_maximum: usize,
        /// Private: live prefix.
        aegis_used: usize = 0,
        pub const InitError = std.mem.Allocator.Error || error{CapacityExceeded};
        pub const ReserveError = InitError || error{CallerBacked};
        pub const AppendError = error{Full};
        pub const PopError = error{Empty};
        pub const AtError = error{OutOfBounds};
        pub fn initBuffer(storage: []T) Self {
            return .{ .aegis_storage = storage, .aegis_gpa = null, .aegis_maximum = storage.len };
        }
        pub fn initAllocated(gpa: std.mem.Allocator, initial: usize, maximum: usize) InitError!Self {
            if (initial > maximum or maximum > std.math.maxInt(usize) / @max(1, @sizeOf(T))) return error.CapacityExceeded;
            return .{ .aegis_storage = try gpa.alloc(T, initial), .aegis_gpa = gpa, .aegis_maximum = maximum };
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_used;
        }
        /// How many it holds as it stands; a full one fails its next append with `Full`.
        pub fn capacity(self: *const Self) usize {
            return self.aegis_storage.len;
        }
        /// Whether the next `append` would fail with `Full`.
        pub fn isFull(self: *const Self) bool {
            return self.aegis_used == self.aegis_storage.len;
        }
        pub fn items(self: *Self) []T {
            return self.aegis_storage[0..self.aegis_used];
        }
        pub fn at(self: *Self, index: usize) AtError!*T {
            if (index >= self.aegis_used) return error.OutOfBounds;
            return &self.aegis_storage[index];
        }
        /// Copies `value` after the prefix; `Full` leaves the buffer as it was.
        pub fn append(self: *Self, value: T) AppendError!void {
            comptime copied(T, "append", "appendFrom");
            if (self.aegis_used == self.aegis_storage.len) return error.Full;
            self.aegis_storage[self.aegis_used] = value;
            self.aegis_used += 1;
        }
        /// Moves `value` after the prefix, by its `moveInto` when `T` declares it, else by assignment; `Full`
        /// leaves it and the buffer as they were.
        pub fn appendFrom(self: *Self, value: *T) AppendError!void {
            if (self.aegis_used == self.aegis_storage.len) return error.Full;
            move.into(T, value, &self.aegis_storage[self.aegis_used]);
            self.aegis_used += 1;
        }
        /// Copies all of `values` after the prefix, or none of them: `Full` leaves the buffer as it was.
        pub fn appendSlice(self: *Self, values: []const T) AppendError!void {
            comptime copied(T, "appendSlice", "appendFrom for each");
            if (values.len > self.aegis_storage.len - self.aegis_used) return error.Full;
            @memcpy(self.aegis_storage[self.aegis_used..][0..values.len], values);
            self.aegis_used += values.len;
        }
        /// Prints after the bytes that are there, as `std.Io.Writer.print` does; for a buffer of `u8`. All of
        /// the text goes in or none of it: `Full` leaves the buffer as it was.
        pub fn print(self: *Self, comptime fmt: []const u8, args: anytype) AppendError!void {
            comptime growth.printable(T);
            // With no allocator there is nothing to refuse but the room.
            growth.print(null, &self.aegis_storage, &self.aegis_used, self.aegis_maximum, fmt, args) catch return error.Full;
        }
        /// The last one, out of the buffer, or null when it is empty.
        pub fn pop(self: *Self) ?T {
            comptime copied(T, "pop", "popInto");
            if (self.aegis_used == 0) return null;
            self.aegis_used -= 1;
            return self.aegis_storage[self.aegis_used];
        }
        /// Moves the last one to `destination`, as `appendFrom` moves; `Empty` leaves `destination` as it was.
        pub fn popInto(self: *Self, destination: *T) PopError!void {
            if (self.aegis_used == 0) return error.Empty;
            self.aegis_used -= 1;
            move.into(T, &self.aegis_storage[self.aegis_used], destination);
        }
        pub const InsertError = error{ OutOfBounds, Full };
        /// Copies `value` in before the entry at `index`, or after the last one where `index` is `len()`, and
        /// moves what follows up by one. A refusal leaves the buffer as it was.
        pub fn insert(self: *Self, index: usize, value: T) InsertError!void {
            comptime copied(T, "insert", "insertFrom");
            if (index > self.aegis_used) return error.OutOfBounds;
            if (self.isFull()) return error.Full;
            const storage: []T = self.aegis_storage;
            prefix.open(T, storage, self.aegis_used, index);
            storage[index] = value;
            self.aegis_used += 1;
        }
        /// `insert` by pointer, as `appendFrom` moves; a refusal leaves `value` too as it was. `value` lies
        /// outside the buffer's storage.
        pub fn insertFrom(self: *Self, index: usize, value: *T) InsertError!void {
            if (index > self.aegis_used) return error.OutOfBounds;
            if (self.isFull()) return error.Full;
            const storage: []T = self.aegis_storage;
            prefix.open(T, storage, self.aegis_used, index);
            move.into(T, value, &storage[index]);
            self.aegis_used += 1;
        }
        /// Takes the entry at `index` out and moves what follows down by one, so the order is kept.
        pub fn remove(self: *Self, index: usize) AtError!T {
            comptime copied(T, "remove", "removeInto");
            const value = (try self.at(index)).*;
            prefix.close(T, self.aegis_storage, self.aegis_used, index);
            self.aegis_used -= 1;
            return value;
        }
        /// `remove` to `destination`, as `appendFrom` moves; a refusal leaves `destination` as it was.
        pub fn removeInto(self: *Self, index: usize, destination: *T) AtError!void {
            move.into(T, try self.at(index), destination);
            prefix.close(T, self.aegis_storage, self.aegis_used, index);
            self.aegis_used -= 1;
        }
        /// Takes the entry at `index` out and puts the last one in its place: one move, whatever the
        /// length, and the order is not kept.
        pub fn swapRemove(self: *Self, index: usize) AtError!T {
            comptime copied(T, "swapRemove", "swapRemoveInto");
            const hole = try self.at(index);
            const value = hole.*;
            const storage: []T = self.aegis_storage;
            hole.* = storage[self.aegis_used - 1];
            self.aegis_used -= 1;
            return value;
        }
        /// `swapRemove` to `destination`, as `appendFrom` moves; a refusal leaves `destination` as it was.
        pub fn swapRemoveInto(self: *Self, index: usize, destination: *T) AtError!void {
            const hole = try self.at(index);
            move.into(T, hole, destination);
            const storage: []T = self.aegis_storage;
            self.aegis_used -= 1;
            if (index != self.aegis_used) move.into(T, &storage[self.aegis_used], hole);
        }
        /// Keeps the first `new_len` entries and cleans the rest, first to last. `OutOfBounds` for more
        /// than there are: a list never grows by it.
        pub fn truncate(self: *Self, new_len: usize, comptime cleanup: fn (*T) void) AtError!void {
            if (new_len > self.aegis_used) return error.OutOfBounds;
            for (self.items()[new_len..]) |*value| cleanup(value);
            self.aegis_used = new_len;
        }
        /// OOM leaves all owners and borrows intact; success moves the prefix without cleanup/copy ownership.
        pub fn reserve(self: *Self, wanted: usize) ReserveError!void {
            if (wanted > self.aegis_maximum) return error.CapacityExceeded;
            if (wanted <= self.aegis_storage.len) return;
            const gpa = self.aegis_gpa orelse return error.CallerBacked;
            self.aegis_storage = try growth.resized(T, gpa, self.aegis_storage, self.aegis_used, wanted);
        }
        pub fn clear(self: *Self, comptime cleanup: fn (*T) void) void {
            for (self.items()) |*value| cleanup(value);
            self.aegis_used = 0;
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*T) void) void {
            self.clear(cleanup);
            if (self.aegis_gpa) |gpa| gpa.free(self.aegis_storage);
            self.* = undefined;
        }
    };
}
