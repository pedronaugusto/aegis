//! A list that grows by itself, up to a maximum the caller states.
const std = @import("std");
const growth = @import("growth.zig");
const copied = @import("prefix.zig").copied;
const Buffer = @import("buffer.zig").Buffer;

/// Entries in order in memory from one allocator, more of it taken as they come in, in steps, and never for
/// more than the maximum. Read and called as `std.ArrayList` is, but that it keeps its allocator, and that
/// what would pass the maximum is refused with `Full`. A refusal, by the maximum or by an allocator with no
/// more, leaves the entries, their storage and the value as they were. What adds an entry may move the
/// storage: a borrow taken before it is over. For a list that takes no memory by itself: `Buffer`, `Array`.
pub fn List(comptime T: type) type {
    return struct {
        const Self = @This();
        /// Private: the entries and their allocator, whose own calls never grow it.
        aegis_buffer: Buffer(T),
        /// `Full` at the maximum, `OutOfMemory` from the allocator below it.
        pub const AppendError = growth.Error;
        pub const InsertError = growth.Error || error{OutOfBounds};
        pub const PopError = Buffer(T).PopError;
        pub const AtError = Buffer(T).AtError;
        /// An empty list, which takes no memory before its first entry. A `maximum` past what memory can
        /// address is as much as it can.
        pub fn init(gpa: std.mem.Allocator, maximum: usize) Self {
            return .{ .aegis_buffer = .{
                .aegis_storage = &.{},
                .aegis_gpa = gpa,
                .aegis_maximum = @min(maximum, std.math.maxInt(usize) / @max(1, @sizeOf(T))),
            } };
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_buffer.len();
        }
        /// How many it holds before it takes more memory.
        pub fn capacity(self: *const Self) usize {
            return self.aegis_buffer.capacity();
        }
        /// Whether it holds its maximum, so the next `append` fails with `Full`.
        pub fn isFull(self: *const Self) bool {
            return self.aegis_buffer.aegis_used == self.aegis_buffer.aegis_maximum;
        }
        pub fn items(self: *Self) []T {
            return self.aegis_buffer.items();
        }
        pub fn constItems(self: *const Self) []const T {
            return self.aegis_buffer.aegis_storage[0..self.aegis_buffer.aegis_used];
        }
        pub fn at(self: *Self, index: usize) AtError!*T {
            return self.aegis_buffer.at(index);
        }
        /// Copies `value` after the last one. It may be one of the list's own.
        pub fn append(self: *Self, value: T) AppendError!void {
            comptime copied(T, "append", "appendFrom");
            const buffer = &self.aegis_buffer;
            if (buffer.aegis_used == buffer.aegis_storage.len) try self.reserveUnused(1);
            buffer.aegis_storage[buffer.aegis_used] = value;
            buffer.aegis_used += 1;
        }
        /// Moves `value` after the last one, by its `moveInto` when `T` declares it, else by assignment. `value`
        /// lies outside the list's storage.
        pub fn appendFrom(self: *Self, value: *T) AppendError!void {
            try self.reserveUnused(1);
            return self.aegis_buffer.appendFrom(value);
        }
        /// Copies all of `values` after the last one, or none of them. They may be the list's own.
        pub fn appendSlice(self: *Self, values: []const T) AppendError!void {
            comptime copied(T, "appendSlice", "appendFrom for each");
            const buffer = &self.aegis_buffer;
            if (values.len > buffer.aegis_storage.len - buffer.aegis_used) {
                if (growth.within(T, values, buffer.aegis_storage)) return self.appendOwn(values);
                try self.reserveUnused(values.len);
            }
            return buffer.appendSlice(values);
        }
        /// The list's own entries once more, read before the storage they lie in is given back.
        fn appendOwn(self: *Self, values: []const T) AppendError!void {
            const buffer = &self.aegis_buffer;
            const gpa = buffer.aegis_gpa.?;
            const used = buffer.aegis_used;
            if (values.len > buffer.aegis_maximum - used) return error.Full;
            const storage = try gpa.alloc(T, growth.step(T, used + values.len, buffer.aegis_maximum));
            @memcpy(storage[0..used], buffer.items());
            @memcpy(storage[used..][0..values.len], values);
            gpa.free(buffer.aegis_storage);
            buffer.aegis_storage = storage;
            buffer.aegis_used = used + values.len;
        }
        /// Prints after the bytes that are there, as `std.Io.Writer.print` does; for a list of `u8`. All of the
        /// text goes in or none of it, and `args` may read the list's own bytes.
        pub fn print(self: *Self, comptime fmt: []const u8, args: anytype) AppendError!void {
            comptime growth.printable(T);
            const buffer = &self.aegis_buffer;
            return growth.print(buffer.aegis_gpa, &buffer.aegis_storage, &buffer.aegis_used, buffer.aegis_maximum, fmt, args);
        }
        /// Copies `value` in before the entry at `index`, or after the last one where `index` is `len()`, and
        /// moves what follows up by one. It may be one of the list's own.
        pub fn insert(self: *Self, index: usize, value: T) InsertError!void {
            comptime copied(T, "insert", "insertFrom");
            if (index > self.len()) return error.OutOfBounds;
            try self.reserveUnused(1);
            return self.aegis_buffer.insert(index, value);
        }
        /// `insert` by pointer, as `appendFrom` moves. `value` lies outside the list's storage.
        pub fn insertFrom(self: *Self, index: usize, value: *T) InsertError!void {
            if (index > self.len()) return error.OutOfBounds;
            try self.reserveUnused(1);
            return self.aegis_buffer.insertFrom(index, value);
        }
        /// The last one, out of the list, or null when it is empty.
        pub fn pop(self: *Self) ?T {
            return self.aegis_buffer.pop();
        }
        /// Moves the last one to `destination`, as `appendFrom` moves; `Empty` leaves `destination` as it was.
        pub fn popInto(self: *Self, destination: *T) PopError!void {
            return self.aegis_buffer.popInto(destination);
        }
        /// Takes the entry at `index` out and moves what follows down by one, so the order is kept.
        pub fn remove(self: *Self, index: usize) AtError!T {
            return self.aegis_buffer.remove(index);
        }
        /// `remove` to `destination`, as `appendFrom` moves; a refusal leaves `destination` as it was.
        pub fn removeInto(self: *Self, index: usize, destination: *T) AtError!void {
            return self.aegis_buffer.removeInto(index, destination);
        }
        /// Takes the entry at `index` out and puts the last one in its place: one move, and the order is not
        /// kept.
        pub fn swapRemove(self: *Self, index: usize) AtError!T {
            return self.aegis_buffer.swapRemove(index);
        }
        /// `swapRemove` to `destination`, as `appendFrom` moves; a refusal leaves `destination` as it was.
        pub fn swapRemoveInto(self: *Self, index: usize, destination: *T) AtError!void {
            return self.aegis_buffer.swapRemoveInto(index, destination);
        }
        /// Keeps the first `new_len` entries and cleans the rest, first to last. `OutOfBounds` for more than
        /// there are: a list never grows by it.
        pub fn truncate(self: *Self, new_len: usize, comptime cleanup: fn (*T) void) AtError!void {
            return self.aegis_buffer.truncate(new_len, cleanup);
        }
        /// Memory for `wanted` entries in all and no more than that, so that many are not refused.
        pub fn reserve(self: *Self, wanted: usize) AppendError!void {
            const buffer = &self.aegis_buffer;
            if (wanted > buffer.aegis_maximum) return error.Full;
            if (wanted <= buffer.aegis_storage.len) return;
            buffer.aegis_storage = try growth.resized(T, buffer.aegis_gpa.?, buffer.aegis_storage, buffer.aegis_used, wanted);
        }
        /// Memory for `more` entries after those there are, so the next `more` are not refused. Takes a step
        /// that grows with the list, as every call that adds entries does.
        pub fn reserveUnused(self: *Self, more: usize) AppendError!void {
            const buffer = &self.aegis_buffer;
            if (more <= buffer.aegis_storage.len - buffer.aegis_used) return;
            if (more > buffer.aegis_maximum - buffer.aegis_used) return error.Full;
            const wanted = growth.step(T, buffer.aegis_used + more, buffer.aegis_maximum);
            buffer.aegis_storage = try growth.resized(T, buffer.aegis_gpa.?, buffer.aegis_storage, buffer.aegis_used, wanted);
        }
        /// Hands the entries on as a slice of their own length, which the caller frees with the allocator the
        /// list was given. The list is then empty, with no memory and the same maximum, and can be filled again.
        pub fn toOwnedSlice(self: *Self) std.mem.Allocator.Error![]T {
            const buffer = &self.aegis_buffer;
            const used = buffer.aegis_used;
            const owned = if (buffer.isFull()) buffer.aegis_storage else try growth.resized(T, buffer.aegis_gpa.?, buffer.aegis_storage, used, used);
            buffer.aegis_storage = &.{};
            buffer.aegis_used = 0;
            return owned;
        }
        /// Cleans every entry, first to last, and keeps the memory.
        pub fn clear(self: *Self, comptime cleanup: fn (*T) void) void {
            self.aegis_buffer.clear(cleanup);
        }
        /// Cleans every entry, first to last, and gives the memory back.
        pub fn deinit(self: *Self, comptime cleanup: fn (*T) void) void {
            self.aegis_buffer.deinit(cleanup);
            self.* = undefined;
        }
    };
}
