//! A priority queue of at most a stated number of entries, in place, with no allocator.
const std = @import("std");
const move = @import("../move.zig");
const copied = @import("prefix.zig").copied;

/// At most `N` entries, the one that orders first always the next out. Entries that compare equal come
/// out in no stated order: where that matters, compare a sequence number too.
///
/// `Context` gives the order: `compare(self, *const T, *const T) std.math.Order`, `.lt` for the one that
/// comes out before the other. An entry's order must not change while it is queued.
pub fn PriorityQueue(comptime T: type, comptime N: usize, comptime Context: type) type {
    if (N == 0) @compileError("priority queue capacity must be nonzero");
    return struct {
        const Self = @This();
        /// Private: a binary heap; only the first `aegis_used` are initialized.
        aegis_storage: [N]T = undefined,
        aegis_used: usize = 0,
        aegis_context: Context,

        /// The empty queue, for a `Context` with no state.
        pub const init: Self = if (@sizeOf(Context) == 0) initContext(undefined) else @compileError("a priority queue whose context has state is made by initContext(context)");
        pub const PushError = error{Full};
        pub const PopError = error{Empty};

        /// The empty queue, ordered through `context`.
        pub fn initContext(context: Context) Self {
            return .{ .aegis_context = context };
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_used;
        }
        pub fn capacity(_: *const Self) usize {
            return N;
        }
        /// Whether the next push would fail with `Full`.
        pub fn isFull(self: *const Self) bool {
            return self.aegis_used == N;
        }
        /// Every entry, the next out first and the rest in no stated order. Read-only, as a change could
        /// break the order.
        pub fn constItems(self: *const Self) []const T {
            return self.aegis_storage[0..self.aegis_used];
        }
        fn before(self: *const Self, a: *const T, b: *const T) bool {
            const order: std.math.Order = self.aegis_context.compare(a, b);
            return order == .lt;
        }
        /// Copies `value` in; `Full` leaves the queue as it was.
        pub fn push(self: *Self, value: T) PushError!void {
            comptime copied(T, "push", "pushFrom");
            var given = value;
            return self.pushFrom(&given);
        }
        /// Moves `value` in, by its `moveInto` when `T` declares it, else by assignment; `Full` leaves it
        /// and the queue as they were. `value` lies outside the queue.
        pub fn pushFrom(self: *Self, value: *T) PushError!void {
            if (self.aegis_used == N) return error.Full;
            var hole = self.aegis_used;
            while (hole != 0) {
                const parent = (hole - 1) / 2;
                if (!self.before(value, &self.aegis_storage[parent])) break;
                move.into(T, &self.aegis_storage[parent], &self.aegis_storage[hole]);
                hole = parent;
            }
            move.into(T, value, &self.aegis_storage[hole]);
            self.aegis_used += 1;
        }
        /// The next one out.
        pub fn peek(self: *const Self) PopError!*const T {
            if (self.aegis_used == 0) return error.Empty;
            return &self.aegis_storage[0];
        }
        /// The one that orders first, out of the queue, or null when it is empty.
        pub fn pop(self: *Self) ?T {
            comptime copied(T, "pop", "popInto");
            if (self.aegis_used == 0) return null;
            const value = self.aegis_storage[0];
            self.refill();
            return value;
        }
        /// `pop` to `destination`, as `pushFrom` moves; `Empty` leaves `destination` as it was.
        pub fn popInto(self: *Self, destination: *T) PopError!void {
            if (self.aegis_used == 0) return error.Empty;
            move.into(T, &self.aegis_storage[0], destination);
            self.refill();
        }
        /// Fills the first place, whose entry is out: the last entry goes where the order wants it, down
        /// from there.
        fn refill(self: *Self) void {
            const live = self.aegis_used - 1;
            self.aegis_used = live;
            if (live == 0) return;
            const last = &self.aegis_storage[live];
            var hole: usize = 0;
            while (hole < live / 2) {
                // `hole` has a child: 2 * hole + 1 is below `live`, and nothing here overflows.
                var child = (2 * hole) + 1;
                if (child + 1 < live and self.before(&self.aegis_storage[child + 1], &self.aegis_storage[child])) child += 1;
                if (!self.before(&self.aegis_storage[child], last)) break;
                move.into(T, &self.aegis_storage[child], &self.aegis_storage[hole]);
                hole = child;
            }
            move.into(T, last, &self.aegis_storage[hole]);
        }
        /// Cleans every entry, in no stated order, and leaves the queue empty.
        pub fn clear(self: *Self, comptime cleanup: fn (*T) void) void {
            for (self.aegis_storage[0..self.aegis_used]) |*value| cleanup(value);
            self.aegis_used = 0;
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*T) void) void {
            self.clear(cleanup);
        }
    };
}
