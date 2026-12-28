//! Slots of one type on a region of their own. The storage never moves, and a freed slot goes back
//! to the pool, never to the system, until the pool ends. One engine, two contracts: a bare index,
//! whose stale use reads the slot's current `T`; or a generational key, refused when stale in every
//! build.
const builtin = @import("builtin");
const std = @import("std");
const Region = @import("../Region.zig");
const Domain = @import("Domain.zig");
const index = @import("index.zig");
const assert = @import("../assert.zig");
const move = @import("../move.zig");
const overlap = @import("overlap.zig");

/// The double-free check follows Zig's runtime safety: on in Debug and ReleaseSafe.
const checked = builtin.optimize == .debug or builtin.optimize == .safe;

pub const Options = struct {
    /// The width of a slot's generation, for a keyed pool; null for a pool of bare indexes.
    generation: ?type = null,
    /// A keyed pool's keys in 8 bytes and as an integer: the position in the bits the generation leaves
    /// of 64. They carry no instance, so a key of another pool of the same `T` and `Tag` is not told
    /// apart: give each pool a tag of its own.
    compact: bool = false,
};

pub fn SlotPool(comptime T: type, comptime Tag: type, comptime options: Options) type {
    if (options.compact and options.generation == null) @compileError("a compact key has a generation: name its width, as .generation = u32");
    return if (options.generation) |G| Keyed(T, Tag, G, options.compact) else Indexed(T, Tag);
}

/// What building a value in place fails with: the maker's own errors beside `Own`.
pub fn InPlaceError(comptime Own: type, comptime init_fn: anytype) type {
    const Return = @typeInfo(@TypeOf(init_fn)).@"fn".return_type.?;
    return switch (@typeInfo(Return)) {
        .error_union => |info| info.error_set || Own,
        else => Own,
    };
}

/// A keyed pool's key with the pool's instance in it. `T` and `Tag` make it the key of one kind of pool.
fn InstanceKey(comptime T: type, comptime Tag: type, comptime G: type) type {
    return struct {
        pub const Brand = Tag;
        /// The type of the values it names.
        pub const Value = T;
        instance: Domain.Instance,
        index: usize,
        generation: G,
    };
}

/// A keyed pool's key in 64 bits: the position low, the generation above it. `T` and `Tag` make it the
/// key of one kind of pool.
fn CompactKey(comptime T: type, comptime Tag: type, comptime G: type) type {
    if (@bitSizeOf(G) >= 64) @compileError("a compact key is 64 bits, and its generation leaves room for a position: " ++ @typeName(G) ++ " does not");
    return packed struct(u64) {
        const Self = @This();
        pub const Brand = Tag;
        /// The type of the values it names.
        pub const Value = T;
        index: @Int(.unsigned, 64 - @bitSizeOf(G)),
        generation: G,

        /// The key as an integer, for a place that holds no other type. Never zero.
        pub fn raw(self: Self) u64 {
            return @bitCast(self);
        }
        /// The key `raw` gave. An integer that is no key, zero among them, is `InvalidKey`; one that was
        /// never given, or is stale, is refused by the pool as any other key is.
        pub fn fromRaw(value: u64) error{InvalidKey}!Self {
            const key: Self = @bitCast(value);
            if (key.generation == 0) return error.InvalidKey;
            return key;
        }
        pub fn eql(self: Self, other: Self) bool {
            return self.raw() == other.raw();
        }
        /// A key or none, in the same 8 bytes: none is zero, which no key is.
        pub const Optional = enum(u64) {
            none = 0,
            _,
            pub fn some(key: Self) Optional {
                return @fromBackingInt(key.raw());
            }
            pub fn unwrap(self: Optional) ?Self {
                return if (self == .none) null else @as(Self, @bitCast(@backingInt(self)));
            }
        };
    };
}

/// Slots named by a bare `Index(Tag, u32)`: four bytes, and a stale index reads the slot's
/// current value of type `T`, a logic error, never another type's bytes.
fn Indexed(comptime T: type, comptime Tag: type) type {
    return struct {
        const Self = @This();
        pub const Handle = index.Index(Tag, u32);
        /// A handle or none, in the same four bytes.
        pub const OptionalHandle = index.OptionalIndex(Tag, u32);
        pub const Error = Region.Error;
        const none = std.math.maxInt(u32);
        pub const Slot = struct {
            value: T,
            /// The next free slot while this one is free.
            next: u32,
            /// Checked builds: whether the slot holds a value.
            live: if (checked) bool else void,
        };
        /// A slot taken by `create`: its handle and its value, to build in place.
        pub const Created = struct { handle: Handle, value: *T };

        /// Private: the pool's own region; it is the region's only grower.
        aegis_region: Region,
        /// Private: the slots pushed, at the region's top.
        aegis_slots: []Slot = &.{},
        /// Private: the newest freed slot, or none.
        aegis_free_head: u32 = none,
        /// Private: the slots holding a value.
        aegis_used: u32 = 0,

        /// The pool owns `region` from here on.
        pub fn init(region: Region) Self {
            return .{ .aegis_region = region };
        }
        /// Returns the region; values in the slots are the caller's to have cleaned.
        pub fn deinit(p: *Self) void {
            p.aegis_region.deinit();
            p.* = undefined;
        }
        /// The newest freed slot, else one more on the region.
        pub inline fn alloc(p: *Self, value: T) Error!Handle {
            const i = try p.take();
            p.aegis_slots[i].value = value;
            return @fromBackingInt(i);
        }
        /// A slot whose value is the caller's to build in place, knowing its own handle.
        pub inline fn create(p: *Self) Error!Created {
            const i = try p.take();
            return .{ .handle = @fromBackingInt(i), .value = &p.aegis_slots[i].value };
        }
        inline fn take(p: *Self) Error!u32 {
            const i = p.aegis_free_head;
            if (i == none) return p.grow();
            const slot = &p.aegis_slots[i];
            p.aegis_free_head = slot.next;
            if (checked) slot.live = true;
            p.aegis_used += 1;
            return i;
        }
        fn grow(p: *Self) Error!u32 {
            const i = try p.push();
            if (checked) p.aegis_slots[i].live = true;
            p.aegis_used += 1;
            return i;
        }
        /// One more slot at the end, uninitialized, and its position.
        fn push(p: *Self) Error!u32 {
            const i = p.aegis_slots.len;
            if (i == none) return error.LimitExceeded;
            p.aegis_slots = try p.aegis_region.extend(Slot, p.aegis_slots, 1);
            return @intCast(i); // safe: fewer than `none` slots, a u32
        }
        /// Room for `n` more values: the next `n` allocs take freed slots and cannot fail.
        pub fn reserve(p: *Self, n: u32) Error!void {
            while (p.aegis_slots.len - p.aegis_used < n) {
                const i = try p.push();
                const slot = &p.aegis_slots[i];
                if (checked) slot.live = false;
                slot.next = p.aegis_free_head;
                p.aegis_free_head = i;
            }
        }
        /// Out of range stops in every build. A freed slot's value stays until the slot is reused.
        pub fn free(p: *Self, h: Handle) void {
            const i = h.raw();
            assert.invariant(i < p.aegis_slots.len, "slot handle out of range");
            const slot = &p.aegis_slots[i];
            if (checked) {
                if (!slot.live) @panic("slot freed twice");
                slot.live = false;
            }
            slot.next = p.aegis_free_head;
            p.aegis_free_head = i;
            p.aegis_used -= 1;
        }
        /// The slot's value, valid until the pool ends whatever is freed or grown. Out of range stops
        /// in every build.
        pub inline fn get(p: *const Self, h: Handle) *T {
            const i = h.raw();
            assert.invariant(i < p.aegis_slots.len, "slot handle out of range");
            return &p.aegis_slots[i].value;
        }
        /// The handle of a value in the pool; a pointer that is not one stops in every build.
        pub fn handleOf(p: *const Self, item: *const T) Handle {
            const at = @intFromPtr(item) -% @intFromPtr(p.aegis_slots.ptr); // safe: compared against the pool's own extent only
            assert.invariant(at < p.aegis_slots.len * @sizeOf(Slot) and at % @sizeOf(Slot) == @offsetOf(Slot, "value"), "pointer is not a value of this pool");
            return @fromBackingInt(@intCast(at / @sizeOf(Slot)));
        }
        pub fn len(p: *const Self) usize {
            return p.aegis_used;
        }
        /// Every slot back at once, pages kept committed; every earlier handle is out of range.
        pub fn recycleAll(p: *Self) void {
            p.aegis_slots = p.aegis_region.truncate(Slot, p.aegis_slots, 0);
            p.aegis_free_head = none;
            p.aegis_used = 0;
        }
    };
}

/// Slots named by a generational key carrying the pool's instance: stale, foreign and
/// out-of-range keys are errors in every build, and a worn-out slot retires. A compact key carries no
/// instance, and a foreign one is not told apart.
fn Keyed(comptime T: type, comptime Tag: type, comptime G: type, comptime compact: bool) type {
    if (@typeInfo(G) != .int or @typeInfo(G).int.signedness != .unsigned or @bitSizeOf(G) == 0)
        @compileError("SlotPool's generation is a nonzero unsigned integer");
    return struct {
        const Self = @This();
        const none = std.math.maxInt(usize);
        pub const Key = if (compact) CompactKey(T, Tag, G) else InstanceKey(T, Tag, G);
        pub const Handle = Key;
        /// A key or none: in a compact pool, in the same 8 bytes.
        pub const OptionalHandle = if (compact) Key.Optional else ?Key;
        /// A live value and its key.
        pub const Entry = struct { key: Key, value: *T };
        pub const ConstEntry = struct { key: Key, value: *const T };
        pub const Slot = struct {
            generation: G = 1,
            next: usize = none,
            state: enum { free, live, retired } = .free,
            value: T = undefined,
        };
        comptime {
            std.debug.assert(@sizeOf(Key) <= 48);
        }
        pub const InitError = error{InvalidInstance};
        pub const KeyError = error{ InvalidKey, AliasedStorage };
        pub const InsertError = Region.Error || error{AliasedStorage};

        /// Private: the pool's own region; it is the region's only grower.
        aegis_region: Region,
        /// Private: the slots pushed, at the region's top.
        aegis_slots: []Slot = &.{},
        aegis_instance: if (compact) void else Domain.Instance,
        /// Private: the newest freed slot, or none.
        aegis_free_head: usize = none,
        /// Private: the slots holding a value.
        aegis_used: usize = 0,
        /// Private: the slots whose generations ran out.
        aegis_retired: usize = 0,

        /// The pool owns `region` from here on: `init(region, instance)`, which refuses an instance no
        /// `Domain` issued. A compact pool's keys carry no instance: `init(region)`, with no error.
        pub const init = if (compact) initCompact else initInstance;
        fn initInstance(region: Region, instance: Domain.Instance) InitError!Self {
            if (instance.serial == 0) return error.InvalidInstance;
            return .{ .aegis_region = region, .aegis_instance = instance };
        }
        fn initCompact(region: Region) Self {
            return .{ .aegis_region = region, .aegis_instance = {} };
        }
        inline fn keyOf(self: *const Self, i: usize, generation: G) Key {
            if (comptime compact) return .{ .index = @intCast(i), .generation = generation }; // safe: grow refuses a slot past the key's positions
            return .{ .instance = self.aegis_instance, .index = i, .generation = generation };
        }
        fn storage(self: *const Self) []Slot {
            return self.aegis_slots;
        }
        /// Moves `source` into the newest freed slot, else one more on the region.
        pub inline fn insert(self: *Self, source: *T) InsertError!Key {
            if (overlap.overlapsOwner(T, source, self)) return error.AliasedStorage;
            if (overlap.overlaps(T, source, self.storage())) return error.AliasedStorage;
            if (self.aegis_free_head == none) try self.grow();
            const i = self.aegis_free_head;
            const slot = &self.aegis_slots[i];
            self.aegis_free_head = slot.next;
            move.intoPoisoning(T, source, &slot.value);
            slot.state = .live;
            self.aegis_used += 1;
            return self.keyOf(i, slot.generation);
        }
        pub fn InsertInPlaceError(comptime init_fn: anytype) type {
            return InPlaceError(Region.Error, init_fn);
        }
        /// A value built in its slot by `init_fn(context, key, &value)`, which returns void or an error
        /// union of void: for a value that keeps its own key or must not be moved. The key names nothing
        /// until `init_fn` returns. On its error the slot's value is erased, without a cleanup, and the
        /// key stays dead for good. `init_fn` may insert into the pool, and must not clear or end it.
        pub fn insertInPlace(self: *Self, context: anytype, comptime init_fn: anytype) InsertInPlaceError(init_fn)!Key {
            if (self.aegis_free_head == none) try self.grow();
            const i = self.aegis_free_head;
            const slot = &self.aegis_slots[i]; // slots never move, whatever init_fn inserts
            self.aegis_free_head = slot.next;
            const key = self.keyOf(i, slot.generation);
            const made = init_fn(context, key, &slot.value);
            if (comptime @typeInfo(@TypeOf(made)) == .error_union) made catch |err| {
                std.crypto.secureZero(u8, std.mem.asBytes(&slot.value));
                self.spend(slot, i);
                return err;
            };
            slot.state = .live;
            self.aegis_used += 1;
            return key;
        }
        fn grow(self: *Self) Region.Error!void {
            @branchHint(.unlikely);
            const i = self.aegis_slots.len;
            if (comptime compact) if (i > std.math.maxInt(@FieldType(Key, "index"))) return error.LimitExceeded;
            self.aegis_slots = try self.aegis_region.extend(Slot, self.aegis_slots, 1);
            self.aegis_slots[i] = .{};
            self.aegis_free_head = i;
        }
        pub inline fn contains(self: *const Self, key: Key) bool {
            if (comptime compact) {
                if (key.index >= self.aegis_slots.len) return false;
            } else {
                if (self.aegis_instance.namespace != key.instance.namespace or self.aegis_instance.serial != key.instance.serial or key.index >= self.aegis_slots.len) return false;
            }
            const slot = &self.aegis_slots[@intCast(key.index)]; // safe: below a slice's length
            return slot.state == .live and slot.generation == key.generation;
        }
        /// The value, valid until it is removed or the pool ends: growth never moves it.
        pub inline fn get(self: *Self, key: Key) KeyError!*T {
            if (!self.contains(key)) return error.InvalidKey;
            return &self.aegis_slots[@intCast(key.index)].value; // safe: contains checked it
        }
        pub inline fn getConst(self: *const Self, key: Key) KeyError!*const T {
            if (!self.contains(key)) return error.InvalidKey;
            return &self.aegis_slots[@intCast(key.index)].value; // safe: contains checked it
        }
        /// The key of a live value in the pool.
        pub fn handleOf(self: *const Self, item: *const T) KeyError!Key {
            const at = @intFromPtr(item) -% @intFromPtr(self.aegis_slots.ptr); // safe: compared against the pool's own extent only
            if (at >= self.aegis_slots.len * @sizeOf(Slot) or at % @sizeOf(Slot) != @offsetOf(Slot, "value")) return error.InvalidKey;
            const i = at / @sizeOf(Slot);
            const slot = &self.aegis_slots[i];
            if (slot.state != .live) return error.InvalidKey;
            return self.keyOf(i, slot.generation);
        }
        pub inline fn remove(self: *Self, key: Key, destination: *T) KeyError!void {
            if (!self.contains(key)) return error.InvalidKey;
            if (overlap.overlapsOwner(T, destination, self) or overlap.overlaps(T, destination, self.storage())) return error.AliasedStorage;
            const i: usize = @intCast(key.index); // safe: contains checked it
            const slot = &self.aegis_slots[i];
            move.intoPoisoning(T, &slot.value, destination);
            self.invalidate(slot, i);
        }
        fn invalidate(self: *Self, slot: *Slot, i: usize) void {
            self.aegis_used -= 1;
            self.spend(slot, i);
        }
        /// Ends the slot's generation: the next one goes on the free list, and a slot out of them retires.
        fn spend(self: *Self, slot: *Slot, i: usize) void {
            if (slot.generation == std.math.maxInt(G)) {
                slot.state = .retired;
                self.aegis_retired += 1;
            } else {
                slot.generation += 1;
                slot.state = .free;
                slot.next = self.aegis_free_head;
                self.aegis_free_head = i;
            }
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_used;
        }
        /// The slots pushed so far, live, free and retired.
        pub fn capacity(self: *const Self) usize {
            return self.aegis_slots.len;
        }
        /// The live values with their keys, in ascending slot order. A value may be removed during the
        /// walk, the one it stands on too; one inserted during it is met if its slot lies ahead.
        pub const Iterator = struct {
            /// Private: use next.
            aegis_pool: *Self,
            aegis_next: usize = 0,
            pub fn next(self: *Iterator) ?Entry {
                const i = self.aegis_pool.nextLive(self.aegis_next) orelse return null;
                self.aegis_next = i + 1;
                const slot = &self.aegis_pool.aegis_slots[i];
                return .{ .key = self.aegis_pool.keyOf(i, slot.generation), .value = &slot.value };
            }
        };
        /// `Iterator` over a `const` pool, its values read-only.
        pub const IteratorConst = struct {
            /// Private: use next.
            aegis_pool: *const Self,
            aegis_next: usize = 0,
            pub fn next(self: *IteratorConst) ?ConstEntry {
                const i = self.aegis_pool.nextLive(self.aegis_next) orelse return null;
                self.aegis_next = i + 1;
                const slot = &self.aegis_pool.aegis_slots[i];
                return .{ .key = self.aegis_pool.keyOf(i, slot.generation), .value = &slot.value };
            }
        };
        fn nextLive(self: *const Self, from: usize) ?usize {
            for (from..@max(from, self.aegis_slots.len)) |i| if (self.aegis_slots[i].state == .live) return i;
            return null;
        }
        pub fn iterator(self: *Self) Iterator {
            return .{ .aegis_pool = self };
        }
        pub fn iteratorConst(self: *const Self) IteratorConst {
            return .{ .aegis_pool = self };
        }
        /// Keeps the values `keep(context, key, &value)` is true for and cleans the others, in ascending
        /// slot order. `keep` may change a value; reentry is forbidden in it and in `cleanup`.
        pub fn retain(self: *Self, context: anytype, comptime keep: fn (@TypeOf(context), Key, *T) bool, comptime cleanup: fn (*T) void) void {
            for (self.storage(), 0..) |*slot, i| {
                if (slot.state != .live or keep(context, self.keyOf(i, slot.generation), &slot.value)) continue;
                var detached: T = undefined;
                move.intoPoisoning(T, &slot.value, &detached);
                self.invalidate(slot, i);
                cleanup(&detached);
            }
        }
        /// Ascending slot order. Cleanup sees detached values; reentry is forbidden.
        pub fn clear(self: *Self, comptime cleanup: fn (*T) void) void {
            for (self.storage(), 0..) |*slot, i| {
                if (slot.state != .live) continue;
                var detached: T = undefined;
                move.intoPoisoning(T, &slot.value, &detached);
                self.invalidate(slot, i);
                cleanup(&detached);
            }
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*T) void) void {
            self.clear(cleanup);
            self.aegis_region.deinit();
            self.* = undefined;
        }
    };
}
