//! A map and a set of at most a stated number of keys, in place, with no allocator.
const std = @import("std");
const move = @import("../move.zig");
const copied = @import("prefix.zig").copied;

/// At most `N` keys, each with a value. The keys and the values lie in two arrays, in the order they came
/// until a removal, which puts the last entry in the hole. A search ends within `N` keys, however they
/// hash.
///
/// `Context` says how keys hash and compare, in the shape std's hash maps take: `hash(self, K) u64` and
/// `eql(self, K, K) bool`. `std.hash_map.AutoContext(K)`, `std.hash_map.StringContext` and an
/// `id.Id`'s own `Context` serve. A key is copied; a slice in one stays its owner's.
pub fn Map(comptime K: type, comptime V: type, comptime N: usize, comptime Context: type) type {
    if (N == 0) @compileError("map capacity must be nonzero");
    if (move.declares(K)) @compileError("bounded: a key is copied, and " ++ @typeName(K) ++ " declares moveInto");
    return struct {
        const Self = @This();
        /// An entry's position, or `N` for none.
        const Place = std.math.IntFittingRange(0, N);
        /// A power of two past `N` by a third or more, so a free slot always ends a search.
        const slots = std.math.ceilPowerOfTwoAssert(usize, N + (N / 3) + 1);
        const mask = slots - 1;

        /// Private: the position of the key that hashes near each slot; `N` where a slot is free.
        aegis_table: [slots]Place = @splat(N),
        /// Private: only the first `aegis_used` are initialized, here and in the values.
        aegis_keys: [N]K = undefined,
        aegis_values: [N]V = undefined,
        aegis_used: usize = 0,
        aegis_context: Context,

        /// The empty map, for a `Context` with no state: `var map: bounded.Map(...) = .init;`.
        pub const init: Self = if (@sizeOf(Context) == 0) initContext(undefined) else @compileError("a map whose context has state is made by initContext(context)");
        pub const InsertError = error{ Full, AlreadyPresent };
        pub const OverwriteError = error{Full};
        pub const RemoveError = error{Missing};

        /// The empty map, hashing and comparing through `context`.
        pub fn initContext(context: Context) Self {
            return .{ .aegis_context = context };
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_used;
        }
        pub fn capacity(_: *const Self) usize {
            return N;
        }
        /// Whether the next new key would fail with `Full`.
        pub fn isFull(self: *const Self) bool {
            return self.aegis_used == N;
        }
        /// The keys, each at its value's place in `values`.
        pub fn keys(self: *const Self) []const K {
            return self.aegis_keys[0..self.aegis_used];
        }
        pub fn values(self: *Self) []V {
            return self.aegis_values[0..self.aegis_used];
        }
        pub fn constValues(self: *const Self) []const V {
            return self.aegis_values[0..self.aegis_used];
        }

        fn home(self: *const Self, key: K) usize {
            const hash: u64 = self.aegis_context.hash(key);
            return @as(usize, @truncate(hash)) & mask;
        }
        /// Where a search for `key` ends: the slot that names it, or the free one it would take.
        fn seek(self: *const Self, key: K) usize {
            var slot = self.home(key);
            while (true) : (slot = (slot + 1) & mask) {
                const place = self.aegis_table[slot];
                if (place == N or self.aegis_context.eql(self.aegis_keys[place], key)) return slot;
            }
        }
        /// The slot that names `key`, or null.
        fn find(self: *const Self, key: K) ?usize {
            const slot = self.seek(key);
            return if (self.aegis_table[slot] == N) null else slot;
        }
        /// The value of the entry `slot` names, or null where the slot is free.
        fn at(self: *Self, slot: usize) ?*V {
            const place = self.aegis_table[slot];
            return if (place == N) null else &self.aegis_values[place];
        }
        /// The slot that names the entry at `place`.
        fn slotOf(self: *const Self, place: usize) usize {
            var slot = self.home(self.aegis_keys[place]);
            while (self.aegis_table[slot] != place) slot = (slot + 1) & mask;
            return slot;
        }
        /// A place for a key that is not there, named by the free slot its search ended at; its value is the
        /// caller's to write.
        fn add(self: *Self, slot: usize, key: K) OverwriteError!*V {
            if (self.aegis_used == N) return error.Full;
            const place = self.aegis_used;
            self.aegis_table[slot] = @intCast(place); // safe: below N, which a Place holds
            self.aegis_keys[place] = key;
            self.aegis_used += 1;
            return &self.aegis_values[place];
        }
        /// Frees a slot and moves back the ones after it that a search would no longer reach, so no slot
        /// is left marked.
        fn vacate(self: *Self, slot: usize) void {
            var hole = slot;
            var next = (slot + 1) & mask;
            while (self.aegis_table[next] != N) : (next = (next + 1) & mask) {
                const start = self.home(self.aegis_keys[self.aegis_table[next]]);
                // Its search begins at or before the hole, counting back from where it is.
                if (((next -% start) & mask) < ((next -% hole) & mask)) continue;
                self.aegis_table[hole] = self.aegis_table[next];
                hole = next;
            }
            self.aegis_table[hole] = N;
        }
        /// Takes out the entry of `slot`, whose value was moved out, and puts the last one in its place.
        fn drop(self: *Self, slot: usize) void {
            const place = self.aegis_table[slot];
            const last = self.aegis_used - 1;
            if (place != last) {
                self.aegis_table[self.slotOf(last)] = place;
                self.aegis_keys[place] = self.aegis_keys[last];
                move.into(V, &self.aegis_values[last], &self.aegis_values[place]);
            }
            self.vacate(slot);
            self.aegis_used = last;
        }

        /// Adds a key with its value. One that is there keeps the value it has (`AlreadyPresent`): to
        /// replace it, `overwrite`. A refusal leaves the map as it was.
        pub fn insert(self: *Self, key: K, value: V) InsertError!void {
            comptime copied(V, "insert", "insertFrom");
            const slot = self.seek(key);
            if (self.at(slot) != null) return error.AlreadyPresent;
            (try self.add(slot, key)).* = value;
        }
        /// `insert` by pointer: the value moves by its `moveInto` when `V` declares it, else by
        /// assignment; a refusal leaves it too as it was.
        pub fn insertFrom(self: *Self, key: K, value: *V) InsertError!void {
            const slot = self.seek(key);
            if (self.at(slot) != null) return error.AlreadyPresent;
            move.into(V, value, try self.add(slot, key));
        }
        /// Gives `key` this value whether or not it is there, and returns the one it had, else null.
        /// `Full` only for a new key.
        pub fn overwrite(self: *Self, key: K, value: V) OverwriteError!?V {
            comptime copied(V, "overwrite", "overwriteFrom");
            const slot = self.seek(key);
            if (self.at(slot)) |held| {
                const displaced = held.*;
                held.* = value;
                return displaced;
            }
            (try self.add(slot, key)).* = value;
            return null;
        }
        /// `overwrite` by pointer, for any `V`: the value `key` had moves to `displaced`, which otherwise
        /// stays as it was. Returns whether one did. `value` and `displaced` lie outside the map.
        pub fn overwriteFrom(self: *Self, key: K, value: *V, displaced: *V) OverwriteError!bool {
            const slot = self.seek(key);
            if (self.at(slot)) |held| {
                move.into(V, held, displaced);
                move.into(V, value, held);
                return true;
            }
            move.into(V, value, try self.add(slot, key));
            return false;
        }
        /// The value of `key`, which is `value` where the key was not there: a count that starts at zero is
        /// `(try counts.getOrInsert(key, 0)).* += 1`.
        pub fn getOrInsert(self: *Self, key: K, value: V) OverwriteError!*V {
            comptime copied(V, "getOrInsert", "insertFrom");
            const slot = self.seek(key);
            if (self.at(slot)) |held| return held;
            const added = try self.add(slot, key);
            added.* = value;
            return added;
        }
        pub fn contains(self: *const Self, key: K) bool {
            return self.find(key) != null;
        }
        /// The value of `key`, or null. A removal ends the borrow.
        pub fn get(self: *Self, key: K) ?*V {
            return self.at(self.seek(key));
        }
        pub fn getConst(self: *const Self, key: K) ?*const V {
            const slot = self.find(key) orelse return null;
            return &self.aegis_values[self.aegis_table[slot]];
        }
        /// Takes `key` out and returns its value, or null where it is not there.
        pub fn remove(self: *Self, key: K) ?V {
            comptime copied(V, "remove", "removeInto");
            const slot = self.find(key) orelse return null;
            const value = self.aegis_values[self.aegis_table[slot]];
            self.drop(slot);
            return value;
        }
        /// `remove` to `destination`, as `insertFrom` moves; `Missing` leaves `destination` as it was.
        pub fn removeInto(self: *Self, key: K, destination: *V) RemoveError!void {
            const slot = self.find(key) orelse return error.Missing;
            move.into(V, &self.aegis_values[self.aegis_table[slot]], destination);
            self.drop(slot);
        }
        /// Cleans every value, in the order of `values`, and leaves the map empty.
        pub fn clear(self: *Self, comptime cleanup: fn (*V) void) void {
            for (self.values()) |*value| cleanup(value);
            self.aegis_table = @splat(N);
            self.aegis_used = 0;
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*V) void) void {
            self.clear(cleanup);
        }
    };
}

/// At most `N` keys and no values: a `Map`'s keys, its `Context` and its bounds. A key that is there
/// already loses nothing by being put in again, so that is an answer and no error.
pub fn Set(comptime K: type, comptime N: usize, comptime Context: type) type {
    return struct {
        const Self = @This();
        const Keys = Map(K, void, N, Context);
        /// Private: the keys, with values of no size.
        aegis_map: Keys,

        /// The empty set, for a `Context` with no state.
        pub const init: Self = .{ .aegis_map = .init };
        pub const InsertError = error{Full};

        /// The empty set, hashing and comparing through `context`.
        pub fn initContext(context: Context) Self {
            return .{ .aegis_map = .initContext(context) };
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_map.len();
        }
        pub fn capacity(_: *const Self) usize {
            return N;
        }
        /// Whether the next new key would fail with `Full`.
        pub fn isFull(self: *const Self) bool {
            return self.aegis_map.isFull();
        }
        /// The keys, in the order they came until a removal, which puts the last one in the hole.
        pub fn keys(self: *const Self) []const K {
            return self.aegis_map.keys();
        }
        pub fn contains(self: *const Self, key: K) bool {
            return self.aegis_map.contains(key);
        }
        /// Puts `key` in, and returns whether it was not there before. `Full` only for a new key.
        pub fn insert(self: *Self, key: K) InsertError!bool {
            const slot = self.aegis_map.seek(key);
            if (self.aegis_map.at(slot) != null) return false;
            _ = try self.aegis_map.add(slot, key);
            return true;
        }
        /// Takes `key` out, and returns whether it was there.
        pub fn remove(self: *Self, key: K) bool {
            return self.aegis_map.remove(key) != null;
        }
        pub fn clear(self: *Self) void {
            self.aegis_map.aegis_table = @splat(N);
            self.aegis_map.aegis_used = 0;
        }
    };
}
