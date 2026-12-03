//! Full-key associations, one per slot of the primary. Every resolve requires the primary's liveness
//! witness: the primary map itself, typed, a keyed `SlotPool` or `DenseSlotMap` whose keys this map
//! holds. An association sits at its key's slot index and is found by comparing the whole key: no
//! hashing, and the entries live on a region of their own, so a value never moves.
const std = @import("std");
const Region = @import("../Region.zig");
const move = @import("../move.zig");
const overlap = @import("overlap.zig");
pub fn SecondaryMap(comptime Primary: type, comptime V: type) type {
    return struct {
        const Self = @This();
        pub const Key = Primary.Key;
        const Entry = struct { key: Key = undefined, value: V = undefined, live: bool = false };
        /// An older association a `put` took its slot from: its key, stale in the primary, and
        /// its value, which the caller now owns and cleans up.
        pub const Evicted = struct { key: Key, value: V };
        pub const PutError = Region.Error || error{ InvalidKey, AlreadyPresent, AliasedStorage };
        pub const KeyError = error{ InvalidKey, Missing, AliasedStorage };
        /// Private: the region the entries grow on.
        aegis_region: Region,
        /// Private: the entries, one per primary slot index reached so far, at the region's top.
        aegis_entries: []Entry = &.{},
        /// The map owns `entries` from here on.
        pub fn init(entries: Region) Self {
            return .{ .aegis_region = entries };
        }
        fn storage(self: *const Self) []Entry {
            return self.aegis_entries;
        }
        /// Associates `source` with `key`, live in `primary`. Where the slot holds an older key's
        /// association, stale since the primary removed it, that association leaves and is
        /// returned for its cleanup. `InvalidKey`: `key` is not live in `primary`, or the slot holds
        /// another primary's key or a newer one. Consumes `source` only on success.
        pub fn put(self: *Self, primary: *const Primary, key: Key, source: *V) PutError!?Evicted {
            if (!primary.contains(key)) return error.InvalidKey;
            if (overlap.overlapsOwner(V, source, self) or overlap.overlaps(V, source, self.storage())) return error.AliasedStorage;
            if (key.index < self.aegis_entries.len) {
                const held = &self.aegis_entries[key.index];
                if (held.live) {
                    if (std.meta.eql(held.key, key)) return error.AlreadyPresent;
                    if (!std.meta.eql(held.key.instance, key.instance) or held.key.generation > key.generation) return error.InvalidKey;
                }
            } else {
                const reached = self.aegis_entries.len;
                self.aegis_entries = try self.aegis_region.extend(Entry, self.aegis_entries, key.index + 1 - reached);
                @memset(self.aegis_entries[reached..], .{});
            }
            const entry = &self.aegis_entries[key.index];
            var evicted: ?Evicted = null;
            if (entry.live) {
                evicted = .{ .key = entry.key, .value = undefined };
                move.intoPoisoning(V, &entry.value, &evicted.?.value);
            }
            entry.key = key;
            entry.live = true;
            move.intoPoisoning(V, source, &entry.value);
            return evicted;
        }
        /// The live association of `key`, or null.
        inline fn find(self: *const Self, key: Key) ?*Entry {
            if (key.index >= self.aegis_entries.len) return null;
            const entry = &self.aegis_entries[key.index];
            if (!entry.live or !std.meta.eql(entry.key, key)) return null;
            return entry;
        }
        pub inline fn get(self: *Self, primary: *const Primary, key: Key) KeyError!*V {
            if (!primary.contains(key)) return error.InvalidKey;
            const entry = self.find(key) orelse return error.Missing;
            return &entry.value;
        }
        pub inline fn getConst(self: *const Self, primary: *const Primary, key: Key) KeyError!*const V {
            if (!primary.contains(key)) return error.InvalidKey;
            const entry = self.find(key) orelse return error.Missing;
            return &entry.value;
        }
        /// Removal needs no witness: stale associations still own values needing cleanup.
        pub fn remove(self: *Self, key: Key, destination: *V) KeyError!void {
            const entry = self.find(key) orelse return error.Missing;
            if (overlap.overlapsOwner(V, destination, self) or overlap.overlaps(V, destination, self.storage())) return error.AliasedStorage;
            move.intoPoisoning(V, &entry.value, destination);
            entry.live = false;
        }
        /// Ascending slot order: every association whose key the primary no longer holds leaves
        /// through `cleanup`.
        pub fn prune(self: *Self, primary: *const Primary, comptime cleanup: fn (*V) void) void {
            for (self.storage()) |*entry| {
                if (!entry.live or primary.contains(entry.key)) continue;
                detach(entry, cleanup);
            }
        }
        pub fn clear(self: *Self, comptime cleanup: fn (*V) void) void {
            for (self.storage()) |*entry| if (entry.live) detach(entry, cleanup);
        }
        fn detach(entry: *Entry, comptime cleanup: fn (*V) void) void {
            var detached: V = undefined;
            move.intoPoisoning(V, &entry.value, &detached);
            entry.live = false;
            cleanup(&detached);
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*V) void) void {
            self.clear(cleanup);
            self.aegis_region.deinit();
            self.* = undefined;
        }
    };
}
