//! Dense values with two-way slot links, each part on a region of its own, so growth moves
//! nothing. Swap removal moves the last value into the hole, and invalidates that value's borrows.
const std = @import("std");
const assert = @import("../assert.zig");
const Region = @import("../Region.zig");
const Domain = @import("Domain.zig");
const slot_pool = @import("slot_pool.zig");
const SlotPool = slot_pool.SlotPool;
const move = @import("../move.zig");
const overlap = @import("overlap.zig");
pub fn DenseSlotMap(comptime T: type, comptime Tag: type) type {
    return struct {
        const Self = @This();
        const Primary = SlotPool(usize, Tag, .{ .generation = u64 });
        pub const Key = Primary.Key;
        /// The three regions a map grows on, each its own: the key slots, the values and the
        /// values' keys.
        pub const Regions = struct { slots: Region, values: Region, keys: Region };
        pub const InitError = Primary.InitError;
        pub const InsertError = Primary.InsertError;
        pub const KeyError = Primary.KeyError;
        aegis_primary: Primary,
        /// Private: the regions the values and their keys grow on.
        aegis_value_region: Region,
        aegis_key_region: Region,
        /// Private: the values and the keys pushed so far, each at its region's top.
        aegis_values: []T = &.{},
        aegis_keys: []Key = &.{},
        /// Private: the live values, the first `used` of them.
        aegis_used: usize = 0,
        /// The map owns `regions` from here on.
        pub fn init(regions: Regions, instance: Domain.Instance) InitError!Self {
            return .{
                .aegis_primary = try Primary.init(regions.slots, instance),
                .aegis_value_region = regions.values,
                .aegis_key_region = regions.keys,
            };
        }
        fn ignore(_: *usize) void {}
        pub fn items(self: *Self) []T {
            return self.aegis_values[0..self.aegis_used];
        }
        pub fn itemsConst(self: *const Self) []const T {
            return self.aegis_values[0..self.aegis_used];
        }
        /// The live values' keys, each at its value's place in `items`. A removal moves the last of both.
        pub fn keys(self: *const Self) []const Key {
            return self.aegis_keys[0..self.aegis_used];
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_used;
        }
        /// Room for one more value and its key.
        fn makeRoom(self: *Self) Region.Error!void {
            if (self.aegis_used == self.aegis_values.len) self.aegis_values = try self.aegis_value_region.extend(T, self.aegis_values, 1);
            if (self.aegis_used == self.aegis_keys.len) self.aegis_keys = try self.aegis_key_region.extend(Key, self.aegis_keys, 1);
        }
        pub fn insert(self: *Self, source: *T) InsertError!Key {
            if (overlap.overlapsOwner(T, source, self) or overlap.overlaps(T, source, self.aegis_values)) return error.AliasedStorage;
            // Room first, so a failure leaves the map as it was; room left over serves the next insert.
            try self.makeRoom();
            var position = self.aegis_used;
            const key = try self.aegis_primary.insert(&position);
            move.intoPoisoning(T, source, &self.aegis_values[self.aegis_used]);
            self.aegis_keys[self.aegis_used] = key;
            self.aegis_used += 1;
            return key;
        }
        pub fn InsertInPlaceError(comptime init_fn: anytype) type {
            return slot_pool.InPlaceError(Region.Error, init_fn);
        }
        /// A value built in its place by `init_fn(context, key, &value)`, which returns void or an error
        /// union of void: for a value that keeps its own key. On its error the place is erased, without a
        /// cleanup, and the key stays dead for good. The key is live from the start and names the unfinished
        /// value until `init_fn` returns. `init_fn` must not change the map, whose next place it builds in: one
        /// that leaves it longer or shorter stops the program in every build.
        pub fn insertInPlace(self: *Self, context: anytype, comptime init_fn: anytype) InsertInPlaceError(init_fn)!Key {
            try self.makeRoom();
            const place = self.aegis_used;
            var position = place;
            const key = self.aegis_primary.insert(&position) catch |err| switch (err) {
                error.AliasedStorage => assert.never("the position is a local"),
                else => |refused| return refused,
            };
            const value = &self.aegis_values[place];
            const made = init_fn(context, key, value);
            assert.invariant(self.aegis_used == place, "a value's init_fn changed the map it is built in");
            if (comptime @typeInfo(@TypeOf(made)) == .error_union) made catch |err| {
                std.crypto.secureZero(u8, std.mem.asBytes(value));
                self.aegis_primary.remove(key, &position) catch assert.never("the key was inserted above and the position is a local");
                return err;
            };
            self.aegis_keys[place] = key;
            self.aegis_used += 1;
            return key;
        }
        pub inline fn contains(self: *const Self, key: Key) bool {
            return self.aegis_primary.contains(key);
        }
        pub inline fn get(self: *Self, key: Key) KeyError!*T {
            const i = (try self.aegis_primary.get(key)).*;
            return &self.aegis_values[i];
        }
        pub inline fn getConst(self: *const Self, key: Key) KeyError!*const T {
            const i = (try self.aegis_primary.getConst(key)).*;
            return &self.aegis_values[i];
        }
        pub fn remove(self: *Self, key: Key, destination: *T) KeyError!void {
            if (!self.contains(key)) return error.InvalidKey;
            if (overlap.overlapsOwner(T, destination, self) or overlap.overlaps(T, destination, self.aegis_values)) return error.AliasedStorage;
            var position: usize = undefined;
            try self.aegis_primary.remove(key, &position);
            move.intoPoisoning(T, &self.aegis_values[position], destination);
            self.aegis_used -= 1;
            if (position != self.aegis_used) {
                move.intoPoisoning(T, &self.aegis_values[self.aegis_used], &self.aegis_values[position]);
                self.aegis_keys[position] = self.aegis_keys[self.aegis_used];
                (self.aegis_primary.get(self.aegis_keys[position]) catch assert.never("the live swapped key retains its primary association")).* = position;
            }
        }
        /// Keeps the values `keep(context, key, &value)` is true for and cleans the others, in reverse
        /// dense order, each asked about once. `keep` may change a value; reentry is forbidden in it and
        /// in `cleanup`.
        pub fn retain(self: *Self, context: anytype, comptime keep: fn (@TypeOf(context), Key, *T) bool, comptime cleanup: fn (*T) void) void {
            var i = self.aegis_used;
            while (i != 0) {
                i -= 1;
                const key = self.aegis_keys[i];
                if (keep(context, key, &self.aegis_values[i])) continue;
                var detached: T = undefined;
                // The last value, which was kept, moves into this place.
                self.remove(key, &detached) catch assert.never("a dense entry is live and detached storage is disjoint");
                cleanup(&detached);
            }
        }
        /// Reverse dense order; cleanup receives detached values, never a stored pointer.
        pub fn clear(self: *Self, comptime cleanup: fn (*T) void) void {
            while (self.aegis_used != 0) {
                var detached: T = undefined;
                self.remove(self.aegis_keys[self.aegis_used - 1], &detached) catch assert.never("the last dense entry is live and detached storage is disjoint");
                cleanup(&detached);
            }
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*T) void) void {
            self.clear(cleanup);
            self.aegis_primary.deinit(ignore);
            self.aegis_value_region.deinit();
            self.aegis_key_region.deinit();
            self.* = undefined;
        }
    };
}
