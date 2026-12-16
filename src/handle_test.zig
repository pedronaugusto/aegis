const std = @import("std");
const shake = @import("shakedown");
const root = @import("root.zig");
const h = root.handle;
const Region = root.Region;
const t = std.testing;
const Tag = struct {};
fn ignore(_: *u32) void {}
fn instance() h.Instance {
    return .{ .namespace = 7, .serial = 1 };
}
/// The keyed pool, as a growing map and on a fixed buffer of `n` slots.
const Keys = h.SlotPool(u32, Tag, .{ .generation = u64 });
fn reserved(bytes: usize) !Region {
    return Region.reserve(.init(bytes));
}
fn Slots(comptime P: type, comptime n: usize) type {
    return struct {
        buffer: [n * @sizeOf(P.Slot)]u8 align(@alignOf(P.Slot)) = undefined,
        fn region(self: *@This()) Region {
            return .fixed(&self.buffer);
        }
    };
}
fn dense(comptime T: type) !h.DenseSlotMap(T, Tag) {
    return .init(.{ .slots = try reserved(1 << 20), .values = try reserved(1 << 20), .keys = try reserved(1 << 20) }, instance());
}

test "A8 domains exhaust without wrapping and checked positions revalidate length" {
    var d = h.Domain.init(123);
    const a = try d.issue();
    const b = try d.issue();
    try t.expect(!a.eql(b));
    d.last = std.math.maxInt(u64);
    try t.expectError(error.InstanceExhausted, d.issue());
    try t.expectEqual(std.math.maxInt(u64), d.last);
    const I = h.Index(Tag, u16);
    var values = [_]u32{ 2, 3 };
    const index = try I.from(1, 2);
    try t.expectEqual(@as(u32, 3), (try index.get(values[0..])).*);
    try t.expectError(error.OutOfBounds, index.get(values[0..1]));
    try t.expectError(error.OutOfBounds, I.from(2, 2));
    const view: []const u32 = &values;
    try t.expect(@TypeOf(try index.get(view)) == *const u32);
}

test "A8 pool stale forged cross-instance and clear keys fail in every mode" {
    var slots: Slots(Keys, 2) = .{};
    var other_slots: Slots(Keys, 2) = .{};
    var domain = h.Domain.init(99);
    var p = try Keys.init(slots.region(), try domain.issue());
    defer p.deinit(ignore);
    var other = try Keys.init(other_slots.region(), try domain.issue());
    defer other.deinit(ignore);
    var value: u32 = 17;
    const key = try p.insert(&value);
    try t.expectError(error.InvalidKey, other.get(key));
    var forged = key;
    forged.instance.namespace += 1;
    try t.expectError(error.InvalidKey, p.get(forged));
    forged = key;
    forged.index = 10;
    try t.expectError(error.InvalidKey, p.get(forged));
    forged = key;
    forged.generation += 1;
    try t.expectError(error.InvalidKey, p.get(forged));
    try t.expectError(error.AliasedStorage, p.remove(key, try p.get(key)));
    try t.expectError(error.AliasedStorage, p.insert(try p.get(key)));
    try t.expectEqual(key, try p.handleOf(try p.get(key)));
    var out: u32 = undefined;
    try p.remove(key, &out);
    try t.expectEqual(@as(u32, 17), out);
    try t.expectError(error.InvalidKey, p.remove(key, &out));
    try t.expectError(error.InvalidKey, p.handleOf(&p.aegis_slots[0].value));
    value = 18;
    const next = try p.insert(&value);
    try t.expect(next.generation != key.generation);
    try t.expectEqual(key.index, next.index);
    try t.expectError(error.InvalidKey, p.get(key));
    p.clear(ignore);
    try t.expectError(error.InvalidKey, p.get(next));
    try t.expectError(error.InvalidInstance, Keys.init(slots.region(), .{ .namespace = 7, .serial = 0 }));
}

test "A8 a value borrow survives growth, and dense swaps fix both links" {
    var map = try Keys.init(try reserved(64 << 20), instance());
    defer map.deinit(ignore);
    var one: u32 = 1;
    const a = try map.insert(&one);
    const borrow = try map.get(a);
    for (0..100_000) |i| {
        var more: u32 = @intCast(i); // safe: below a hundred thousand
        _ = try map.insert(&more);
    }
    try t.expectEqual(borrow, try map.get(a));
    try t.expectEqual(@as(u32, 1), borrow.*);
    try t.expectEqual(@as(usize, 100_001), map.len());
    var d = try dense(u32);
    defer d.deinit(ignore);
    var keys: [20]@TypeOf(d).Key = undefined;
    for (&keys, 0..) |*key, i| {
        var value: u32 = @intCast(i); // safe: fixture has twenty entries
        key.* = try d.insert(&value);
    }
    var removed: u32 = undefined;
    try d.remove(keys[3], &removed);
    try t.expectEqual(@as(u32, 3), removed);
    try t.expectEqual(@as(u32, 19), d.items()[3]);
    try t.expectEqual(@as(u32, 19), (try d.get(keys[19])).*);
    try t.expect(!d.contains(keys[3]));
    for (keys, 0..) |key, i| {
        if (i == 3) continue;
        try t.expectEqual(@as(u32, @intCast(i)), (try d.get(key)).*); // safe: fixture index fits u32
    }
    try t.expectError(error.AliasedStorage, d.remove(keys[19], try d.get(keys[19])));
}

const Resource = struct {
    allocation: []u8,
    gpa: std.mem.Allocator,
    pub fn moveInto(self: *Resource, destination: *Resource) void {
        destination.* = self.*;
        self.* = undefined;
    }
    pub fn cleanup(self: *Resource) void {
        self.gpa.free(self.allocation);
        self.* = undefined;
    }
};
fn allocated(comptime is_dense: bool, gpa: std.mem.Allocator) !void {
    var map = if (is_dense) try dense(Resource) else try h.SlotPool(Resource, Tag, .{ .generation = u64 }).init(try reserved(1 << 20), instance());
    defer map.deinit(Resource.cleanup);
    const key = try acquire(gpa, &map, 8);
    _ = try acquire(gpa, &map, 2);
    var detached: Resource = undefined;
    try map.remove(key, &detached);
    detached.cleanup();
    _ = try acquire(gpa, &map, 4);
    map.clear(Resource.cleanup);
}
fn acquire(gpa: std.mem.Allocator, map: anytype, n: usize) !@typeInfo(@TypeOf(map)).pointer.child.Key {
    var item: Resource = .{ .gpa = gpa, .allocation = try gpa.alloc(u8, n) };
    errdefer item.cleanup();
    return map.insert(&item);
}
fn allocatedSlots(gpa: std.mem.Allocator) !void {
    return allocated(false, gpa);
}
fn allocatedDense(gpa: std.mem.Allocator) !void {
    return allocated(true, gpa);
}
test "A8 all allocation failures and owning cleanup on NoResize" {
    var nr = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(nr.allocator(), allocatedSlots, .{});
    try t.checkAllAllocationFailures(nr.allocator(), allocatedDense, .{});
}

test "A8 secondary exact-key witness rejects stale associations, a newer key's put evicts the older one, and prune cleans" {
    var map = try Keys.init(try reserved(1 << 20), instance());
    defer map.deinit(ignore);
    var secondary = h.SecondaryMap(Keys, u32).init(try reserved(1 << 20));
    defer secondary.deinit(ignore);
    var value: u32 = 9;
    const old = try map.insert(&value);
    value = 44;
    try t.expectEqual(null, try secondary.put(&map, old, &value));
    const borrow = try secondary.get(&map, old);
    try t.expectEqual(@as(u32, 44), borrow.*);
    value = 1;
    try t.expectError(error.AlreadyPresent, secondary.put(&map, old, &value));
    try map.remove(old, &value);
    const new = try map.insert(&value);
    try t.expectEqual(old.index, new.index);
    try t.expectError(error.InvalidKey, secondary.get(&map, old));
    try t.expectError(error.Missing, secondary.get(&map, new));
    // The older key is no longer the primary's: refused, the slot's association kept.
    value = 7;
    try t.expectError(error.InvalidKey, secondary.put(&map, old, &value));
    // The newer key takes the slot and hands back the older association for its cleanup.
    value = 45;
    const evicted = (try secondary.put(&map, new, &value)).?;
    try t.expectEqual(old, evicted.key);
    try t.expectEqual(@as(u32, 44), evicted.value);
    secondary.prune(&map, ignore);
    try t.expectEqual(@as(u32, 45), (try secondary.get(&map, new)).*);
    try t.expectError(error.Missing, secondary.remove(old, &value));
}

test "A8 secondary refuses a key at a slot another primary's key holds" {
    var first = try Keys.init(try reserved(1 << 20), instance());
    defer first.deinit(ignore);
    var second = try Keys.init(try reserved(1 << 20), .{ .namespace = 1, .serial = 2 });
    defer second.deinit(ignore);
    var secondary = h.SecondaryMap(Keys, u32).init(try reserved(1 << 20));
    defer secondary.deinit(ignore);
    var value: u32 = 3;
    const a = try first.insert(&value);
    const b = try second.insert(&value);
    try t.expectEqual(a.index, b.index);
    value = 10;
    try t.expectEqual(null, try secondary.put(&first, a, &value));
    value = 20;
    try t.expectError(error.InvalidKey, secondary.put(&second, b, &value));
    try t.expectEqual(@as(u32, 10), (try secondary.get(&first, a)).*);
}

/// A model of the secondary map: per primary slot, the key last associated and its value, kept
/// against the primary's own churn, which leaves associations stale until a newer key evicts them,
/// a remove takes them, or a prune cleans them.
fn secondaryTrace(_: void, c: *shake.Case) !void {
    var slots: Slots(Keys, 8) = .{};
    var primary = try Keys.init(slots.region(), instance());
    defer primary.deinit(ignore);
    var secondary = h.SecondaryMap(Keys, u32).init(try reserved(1 << 20));
    defer secondary.deinit(ignore);
    const Held = struct { key: Keys.Key, value: u32 };
    // The primary's live keys, by their own slot, and the model's association per slot.
    var live: [8]?Keys.Key = @splat(null);
    var model: [8]?Held = @splat(null);
    // Keys the primary removed, to try against the map.
    var stale: [8]?Keys.Key = @splat(null);
    for (0..160) |_| {
        const i = shake.gen.intRange(c.source, usize, 0, 7);
        switch (shake.gen.intRange(c.source, u8, 0, 5)) {
            // The primary inserts or removes; the map is not told.
            0 => if (live[i]) |key| {
                var gone: u32 = undefined;
                try primary.remove(key, &gone);
                stale[key.index] = key;
                live[i] = null;
            } else {
                var seed: u32 = 0;
                const key = try primary.insert(&seed);
                live[i] = key;
            },
            // A put with a live key: an association of its own key refused, an older one evicted.
            1, 2 => if (live[i]) |key| {
                var value = shake.gen.int(c.source, u32);
                const expected = value;
                const slot = key.index;
                if (model[slot]) |held| if (std.meta.eql(held.key, key)) {
                    try t.expectError(error.AlreadyPresent, secondary.put(&primary, key, &value));
                    continue;
                };
                const evicted = try secondary.put(&primary, key, &value);
                if (model[slot]) |held| {
                    try t.expectEqual(held.key, evicted.?.key);
                    try t.expectEqual(held.value, evicted.?.value);
                } else try t.expectEqual(null, evicted);
                model[slot] = .{ .key = key, .value = expected };
            },
            // A put or a get with a stale key: refused by the witness, nothing changed.
            3 => if (stale[i]) |key| if (!primary.contains(key)) {
                var value: u32 = 0;
                try t.expectError(error.InvalidKey, secondary.put(&primary, key, &value));
                try t.expectError(error.InvalidKey, secondary.get(&primary, key));
            },
            // A remove, needing no witness: the association of exactly that key, else Missing.
            4 => {
                const key = live[i] orelse stale[i] orelse continue;
                var out: u32 = undefined;
                if (model[key.index]) |held| if (std.meta.eql(held.key, key)) {
                    try secondary.remove(key, &out);
                    try t.expectEqual(held.value, out);
                    model[key.index] = null;
                    continue;
                };
                try t.expectError(error.Missing, secondary.remove(key, &out));
            },
            // A prune: every association whose key the primary no longer holds leaves.
            else => {
                secondary.prune(&primary, ignore);
                for (&model) |*held| if (held.*) |h_| if (!primary.contains(h_.key)) {
                    held.* = null;
                };
            },
        }
        for (model) |held| if (held) |h_| if (primary.contains(h_.key)) {
            try t.expectEqual(h_.value, (try secondary.get(&primary, h_.key)).*);
        };
        for (live) |key| if (key) |k| if (model[k.index] == null or !std.meta.eql(model[k.index].?.key, k)) {
            try t.expectError(error.Missing, secondary.get(&primary, k));
        };
    }
}
test "A8 secondary churn against a model: a newer key's put evicts and returns the older association, an older key is refused" {
    try shake.check(t.allocator, {}, secondaryTrace, .{ .cases = 256, .seed = 0x5ec0 });
}

fn trace(_: void, c: *shake.Case) !void {
    var slots: Slots(Keys, 8) = .{};
    var p = try Keys.init(slots.region(), instance());
    var keys: [8]?Keys.Key = @splat(null);
    var oracle: [8]u32 = @splat(0);
    var count: usize = 0;
    for (0..128) |_| {
        const i = shake.gen.intRange(c.source, usize, 0, 7);
        if (keys[i]) |key| {
            try t.expectEqual(oracle[i], (try p.get(key)).*);
            var removed: u32 = undefined;
            try p.remove(key, &removed);
            try t.expectEqual(oracle[i], removed);
            try t.expect(!p.contains(key));
            keys[i] = null;
            count -= 1;
        } else {
            var value = shake.gen.int(c.source, u32);
            oracle[i] = value;
            keys[i] = try p.insert(&value);
            count += 1;
        }
        try t.expectEqual(count, p.len());
        for (keys, oracle) |key, expected| if (key) |live| {
            try t.expectEqual(expected, (try p.get(live)).*);
        };
    }
    p.deinit(ignore);
}
test "A8 generated churn has independent live-set oracle" {
    try shake.check(t.allocator, {}, trace, .{ .cases = 128 });
}

test "A8 transfers reject aliasing the owner metadata before mutation" {
    const P = h.SlotPool(usize, Tag, .{ .generation = u64 });
    var slots: Slots(P, 1) = .{};
    var p = try P.init(slots.region(), instance());
    try t.expectError(error.AliasedStorage, p.insert(&p.aegis_used));
    try t.expectEqual(@as(usize, 0), p.len());
    var source: usize = 8;
    const key = try p.insert(&source);
    try t.expectError(error.AliasedStorage, p.remove(key, &p.aegis_used));
    try t.expectEqual(@as(usize, 1), p.len());
    try t.expectEqual(@as(usize, 8), (try p.get(key)).*);
}

fn secondaryAllocations(gpa: std.mem.Allocator) !void {
    var slots: Slots(Keys, 4) = .{};
    var primary = try Keys.init(slots.region(), instance());
    defer primary.deinit(ignore);
    var secondary = h.SecondaryMap(Keys, Resource).init(try reserved(1 << 20));
    defer secondary.deinit(Resource.cleanup);
    for (0..4) |_| {
        var seed: u32 = 1;
        const key = try primary.insert(&seed);
        if (try putResource(gpa, &secondary, &primary, key)) |evicted| {
            var value = evicted.value;
            value.cleanup();
        }
    }
    var removed: u32 = undefined;
    const first: Keys.Key = .{ .instance = instance(), .index = 0, .generation = 1 };
    try primary.remove(first, &removed);
    // A newer key at the first slot evicts its stale association, owned by the caller from here.
    var seed: u32 = 2;
    const again = try primary.insert(&seed);
    var evicted = (try putResource(gpa, &secondary, &primary, again)).?;
    evicted.value.cleanup();
    try primary.remove(again, &removed);
    secondary.prune(&primary, Resource.cleanup);
}
fn putResource(gpa: std.mem.Allocator, secondary: *h.SecondaryMap(Keys, Resource), primary: *const Keys, key: Keys.Key) !?h.SecondaryMap(Keys, Resource).Evicted {
    var value: Resource = .{ .gpa = gpa, .allocation = try gpa.alloc(u8, 3) };
    errdefer value.cleanup();
    return try secondary.put(primary, key, &value);
}
test "A8 secondary owning values: every allocation failure, an evicted association and stale prune cleanup" {
    var nr = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(nr.allocator(), secondaryAllocations, .{});
}
fn denseTrace(_: void, c: *shake.Case) !void {
    var map = try dense(u32);
    defer map.deinit(ignore);
    var keys: [8]?@TypeOf(map).Key = @splat(null);
    var values: [8]u32 = @splat(0);
    var count: usize = 0;
    for (0..128) |_| {
        const i = shake.gen.intRange(c.source, usize, 0, 7);
        if (keys[i]) |key| {
            var removed: u32 = undefined;
            try map.remove(key, &removed);
            try t.expectEqual(values[i], removed);
            try t.expect(!map.contains(key));
            keys[i] = null;
            count -= 1;
        } else {
            var value = shake.gen.int(c.source, u32);
            values[i] = value;
            keys[i] = try map.insert(&value);
            count += 1;
        }
        try t.expectEqual(count, map.items().len);
        for (keys, values) |key, value| if (key) |live| {
            try t.expectEqual(value, (try map.get(live)).*);
        };
    }
}
test "A8 generated dense swaps preserve independent keyed values" {
    try shake.check(t.allocator, {}, denseTrace, .{ .cases = 128 });
}

test "A8 a refused commit and a full region preserve live keys, values and borrows" {
    var map = try Keys.init(try reserved(1 << 20), instance());
    defer map.deinit(ignore);
    var value: u32 = 23;
    const key = try map.insert(&value);
    const borrow = try map.get(key);
    // The first commit holds 64 KiB of slots; the next insert past them needs a commit.
    while (map.capacity() * @sizeOf(Keys.Slot) + @sizeOf(Keys.Slot) <= map.aegis_region.committed().raw()) {
        var filler: u32 = 0;
        _ = try map.insert(&filler);
    }
    const live = map.len();
    Region.testing.refuse_commit = true;
    defer Region.testing.refuse_commit = false;
    value = 24;
    try t.expectError(error.OutOfMemory, map.insert(&value));
    try t.expectEqual(@as(u32, 24), value);
    try t.expectEqual(live, map.len());
    try t.expectEqual(borrow, try map.get(key));
    try t.expectEqual(@as(u32, 23), borrow.*);

    var slots: Slots(Keys, 1) = .{};
    var full = try Keys.init(slots.region(), instance());
    defer full.deinit(ignore);
    _ = try full.insert(&value);
    try t.expectError(error.LimitExceeded, full.insert(&value));
}

const owners = @import("own.zig");
const OwnedResource = owners.Owned(Resource, Resource.cleanup);
fn allocatedOwned(comptime is_dense: bool, gpa: std.mem.Allocator) !void {
    var map = if (is_dense) try dense(OwnedResource) else try h.SlotPool(OwnedResource, Tag, .{ .generation = u64 }).init(try reserved(1 << 20), instance());
    defer map.deinit(OwnedResource.deinit);
    var source = OwnedResource.init(.{ .gpa = gpa, .allocation = try gpa.dupe(u8, "owned") });
    const key = blk: {
        errdefer source.deinit();
        _ = source.borrow(); // Bind the Debug address before explicit transfer.
        break :blk try map.insert(&source);
    };
    try t.expectEqualStrings("owned", (try map.get(key)).borrow().allocation);
    for (0..64) |_| {
        var more = OwnedResource.init(.{ .gpa = gpa, .allocation = &.{} });
        _ = try map.insert(&more); // Growth moves no owner: the bound address stays.
    }
    try t.expectEqualStrings("owned", (try map.get(key)).borrow().allocation);
    var detached: OwnedResource = undefined;
    try map.remove(key, &detached);
    detached.deinit();
    try t.expect(!map.contains(key));
}
fn allocatedOwnedSlots(gpa: std.mem.Allocator) !void {
    try allocatedOwned(false, gpa);
}
fn allocatedOwnedDense(gpa: std.mem.Allocator) !void {
    try allocatedOwned(true, gpa);
}
test "A8 published A7 bound Owned moves, growth, removal and allocation failure cleanup" {
    var nr = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(nr.allocator(), allocatedOwnedSlots, .{});
    try t.checkAllAllocationFailures(nr.allocator(), allocatedOwnedDense, .{});
}

// A pool with a two-bit generation runs every slot out of generations, so retirement is reached in a few steps.
const Narrow = h.SlotPool(u32, Tag, .{ .generation = u2 });
test "A8 narrow generations retire a slot that used them all and removals stale every older key" {
    var slots: Slots(Narrow, 2) = .{};
    var p = try Narrow.init(slots.region(), instance());
    var previous: [6]Narrow.Key = undefined;
    for (0..6) |i| {
        var value: u32 = 31;
        const key = try p.insert(&value);
        previous[i] = key;
        for (previous[0..i]) |old| try t.expect(!p.contains(old));
        var removed: u32 = undefined;
        try p.remove(key, &removed);
    }
    var value: u32 = 11;
    try t.expectError(error.LimitExceeded, p.insert(&value));
    try t.expectEqual(@as(u32, 11), value);
    p.clear(ignore);
    try t.expectError(error.LimitExceeded, p.insert(&value));
    try t.expectEqual(@as(usize, 2), p.aegis_retired);
}

test "A8 narrow generations retire a slot through clear" {
    var slots: Slots(Narrow, 1) = .{};
    var p = try Narrow.init(slots.region(), instance());
    for (0..3) |_| {
        var value: u32 = 1;
        const key = try p.insert(&value);
        p.clear(ignore);
        try t.expect(!p.contains(key));
    }
    var value: u32 = 2;
    try t.expectError(error.LimitExceeded, p.insert(&value));
    try t.expectEqual(@as(usize, 1), p.aegis_retired);
}

test "SlotPool indexes are four bytes, reuse the newest freed slot and never move a value" {
    const P = h.SlotPool(u64, Tag, .{});
    try t.expectEqual(4, @sizeOf(P.Handle));
    try t.expectEqual(4, @sizeOf(P.OptionalHandle));
    var pool = P.init(try reserved(64 << 20));
    defer pool.deinit();
    const first = try pool.alloc(7);
    const kept = pool.get(first);
    var handles: [100_000]P.Handle = undefined;
    for (&handles, 0..) |*handle, i| handle.* = try pool.alloc(i);
    try t.expectEqual(kept, pool.get(first));
    try t.expectEqual(@as(u64, 7), kept.*);
    pool.free(handles[10]);
    pool.free(handles[20]);
    try t.expectEqual(handles[20], try pool.alloc(1));
    try t.expectEqual(handles[10], try pool.alloc(2));
    try t.expectEqual(first, pool.handleOf(kept));
    try t.expectEqual(@as(usize, 100_001), pool.len());
    const optional: P.OptionalHandle = .some(first);
    try t.expectEqual(first, optional.unwrap().?);
    try t.expectEqual(@as(?P.Handle, null), P.OptionalHandle.none.unwrap());
    const built = try pool.create();
    built.value.* = @backingInt(built.handle);
    try t.expectEqual(@as(u64, @backingInt(built.handle)), pool.get(built.handle).*);
    pool.recycleAll();
    try t.expectEqual(@as(usize, 0), pool.len());
    try t.expectEqual(first, try pool.alloc(9));
}

test "SlotPool on a fixed buffer runs out at its end" {
    var buffer: [64]u8 align(8) = undefined;
    const P = h.SlotPool(u32, Tag, .{});
    var pool = P.init(Region.fixed(&buffer));
    defer pool.deinit();
    var n: usize = 0;
    while (pool.alloc(1)) |_| n += 1 else |err| try t.expectEqual(error.LimitExceeded, err);
    try t.expectEqual(64 / @sizeOf(P.Slot), n);
}

/// The indexed pool against a model: a value per live handle, and the free order.
fn slotTrace(_: void, case: *shake.Case) anyerror!void {
    const P = h.SlotPool(u32, Tag, .{});
    var buffer: [512]u8 align(8) = undefined;
    var pool = P.init(if (shake.gen.boolean(case.source)) try reserved(1 << 20) else Region.fixed(&buffer));
    defer pool.deinit();
    var live: std.ArrayList(struct { handle: P.Handle, value: u32 }) = .empty;
    defer live.deinit(t.allocator);
    var freed: std.ArrayList(P.Handle) = .empty;
    defer freed.deinit(t.allocator);
    for (0..128) |step| {
        switch (shake.gen.intRange(case.source, u8, 0, 3)) {
            0, 1 => if (pool.alloc(@intCast(step))) |handle| {
                if (freed.pop()) |expected| try t.expectEqual(expected, handle);
                try live.append(t.allocator, .{ .handle = handle, .value = @intCast(step) });
            } else |err| {
                try t.expectEqual(error.LimitExceeded, err);
                try t.expectEqual(@as(usize, 0), freed.items.len);
            },
            2 => if (live.items.len != 0) {
                const at = shake.gen.intRange(case.source, usize, 0, live.items.len - 1);
                const gone = live.swapRemove(at);
                pool.free(gone.handle);
                try freed.append(t.allocator, gone.handle);
            },
            3 => if (shake.gen.intRange(case.source, u8, 0, 15) == 0) {
                pool.recycleAll();
                live.clearRetainingCapacity();
                freed.clearRetainingCapacity();
            },
            else => unreachable,
        }
        try t.expectEqual(live.items.len, pool.len());
        for (live.items) |entry| try t.expectEqual(entry.value, pool.get(entry.handle).*);
    }
}

test "SlotPool generated traces of allocs, frees and recycles agree with a model" {
    try shake.check(t.allocator, {}, slotTrace, .{ .cases = 512, .seed = 0x5107 });
}

test "Offset names a byte of a region's live memory, checked in every build" {
    const O = h.Offset(Tag, u16);
    var r = try reserved(1 << 20);
    defer r.deinit();
    _ = try r.push(u8, 3);
    const word = try r.create(u32);
    word.* = 0xfeed;
    const at = try O.of(&r, word);
    try t.expectEqual(@as(u16, 4), at.raw());
    try t.expectEqual(word, try at.get(&r, u32));
    try t.expectError(error.OutOfBounds, O.fromRaw(5).get(&r, u32));
    try t.expectError(error.OutOfBounds, O.fromRaw(6).get(&r, u32));
    _ = try r.push(u8, 70_000);
    const far = try r.create(u8);
    try t.expectError(error.OutOfBounds, O.of(&r, far));
    try t.expectEqual(@as(u32, 70_008), (try h.Offset(Tag, u32).of(&r, far)).raw());
}

const Runs = h.RunPool(u32, Tag);
fn runs() !Runs {
    return .init(try reserved(64 << 20), try reserved(64 << 20), try reserved(1 << 20));
}

test "RunPool fits first in index order, coalesces, and grows at the end" {
    var p = try runs();
    defer p.deinit();
    const a = try p.alloc(4);
    const b = try p.alloc(4);
    const c = try p.alloc(4);
    try t.expectEqual(@as(u32, 8), c.start.raw());
    @memset(p.slice(b), 7);
    const kept = p.slice(b).ptr;
    p.free(a);
    p.free(c); // the last run: the end comes back to it
    try t.expectEqual(@as(usize, 4), p.used());
    const small = try p.alloc(3);
    try t.expectEqual(@as(u32, 0), small.start.raw());
    const big = try p.alloc(6); // no free span holds six: the end grows
    try t.expectEqual(@as(u32, 8), big.start.raw());
    p.free(small);
    p.free(b); // joins the span before it: [0, 8) free
    const joined = try p.alloc(8);
    try t.expectEqual(@as(u32, 0), joined.start.raw());
    try t.expectEqual(kept, p.slice(joined)[4..].ptr);
    // A run that ends the pool grows in place; one followed by a free span grows into it.
    const grown = try p.realloc(big, 10);
    try t.expectEqual(big.start, grown.start);
    const shrunk = try p.realloc(joined, 2);
    try t.expectEqual(joined.start, shrunk.start);
    const regrown = try p.realloc(shrunk, 8);
    try t.expectEqual(joined.start, regrown.start);
    try t.expectEqual(@as(usize, 18), p.used());
    p.recycleAll();
    try t.expectEqual(@as(usize, 0), p.used());
    try t.expectEqual(@as(u32, 0), (try p.alloc(1)).start.raw());
}

test "RunPool keeps thousands of free spans in its tree and gives them all back" {
    var p = try runs();
    defer p.deinit();
    var all: [5000]Runs.Run = undefined;
    // Runs longer than a bin holds, so every free joins the tree at once.
    for (&all, 0..) |*run, i| {
        run.* = try p.alloc(@intCast(i % 7 + Runs.bin_max + 1));
        @memset(p.slice(run.*), @intCast(i));
    }
    // Every other run freed: as many spans, none adjacent, which splits the tree's nodes.
    for (all, 0..) |run, i| if (i % 2 == 0) p.free(run);
    for (all, 0..) |run, i| if (i % 2 == 1) for (p.slice(run)) |item| try t.expectEqual(@as(u32, @intCast(i)), item);
    // Small runs fit the lowest spans first.
    const first = try p.alloc(1);
    try t.expectEqual(@as(u32, 0), first.start.raw());
    p.free(first);
    var i: usize = all.len;
    while (i > 1) {
        i -= 2;
        p.free(all[i + 1]);
    }
    try t.expectEqual(@as(usize, 0), p.used());
    try t.expectEqual(@as(u32, 0), (try p.alloc(3)).start.raw());
}

test "RunPool finds a span moved up to where a later leaf's first span was" {
    var p = try runs();
    defer p.deinit();
    // Runs are whole units, longer than a bin holds, so every free joins the tree at once.
    const unit = Runs.bin_max + 1;
    // A one-unit run and a three-unit run, sixty times. The short ones freed in order make sixty
    // spans in two leaves: from 0 to 80 and from 84 to 236, the second's key 84.
    var ones: [60]Runs.Run = undefined;
    var threes: [60]Runs.Run = undefined;
    for (&ones, &threes, 0..) |*one, *three, i| {
        one.* = try p.alloc(unit);
        three.* = try p.alloc(3 * unit);
        @memset(p.slice(three.*), @intCast(i));
    }
    for (ones) |one| p.free(one);
    // The run at 81 grows over the span at 84, the second leaf's first, which goes.
    var run = try p.realloc(threes[20], 4 * unit);
    try t.expectEqual(@as(u32, 81 * unit), run.start.raw());
    // Back at one unit it frees [82, 85): a span of the first leaf, its start below 84.
    run = try p.realloc(run, unit);
    // At three it moves that span's start up to 84, the second leaf's key.
    run = try p.realloc(run, 3 * unit);
    try t.expectEqual(@as(u32, 81 * unit), run.start.raw());
    // Freed, it joins the spans either side, [80, 81) and [84, 85), so five units fit at 80.
    p.free(run);
    try t.expectEqual(@as(u32, 80 * unit), (try p.alloc(5 * unit)).start.raw());
    for (threes, 0..) |three, i| if (i != 20) for (p.slice(three)) |item| try t.expectEqual(@as(u32, @intCast(i)), item);
}

/// The run pool's model: who owns each item below the end (a run's id, `binned` while a bin holds
/// it, zero while a joined span does), and each length's bin, newest last.
const RunModel = struct {
    owner: std.ArrayList(u32) = .empty,
    bins: [Runs.bin_max + 1]std.ArrayList(u32) = @splat(.empty),

    const binned = std.math.maxInt(u32);

    fn deinit(m: *RunModel) void {
        m.owner.deinit(t.allocator);
        for (&m.bins) |*bin| bin.deinit(t.allocator);
    }
    fn reset(m: *RunModel) void {
        m.owner.clearRetainingCapacity();
        for (&m.bins) |*bin| bin.clearRetainingCapacity();
    }
    /// Free items at the end go back to it; binned ones stay until they join.
    fn trim(m: *RunModel) void {
        while (m.owner.items.len != 0 and m.owner.items[m.owner.items.len - 1] == 0) _ = m.owner.pop();
    }
    fn mark(m: *RunModel, start: u32, len: u32, value: u32) void {
        for (m.owner.items[start..][0..len]) |*item| item.* = value;
    }
    fn binRun(m: *RunModel, start: u32, len: u32) !void {
        m.mark(start, len, binned);
        try m.bins[len].append(t.allocator, start);
    }
    /// Where `alloc(n)` puts its run, the model's bins and joins moved as the pool moves them.
    fn alloc(m: *RunModel, n: u32) !u32 {
        if (n <= Runs.bin_max) {
            if (m.bins[n].pop()) |start| {
                m.mark(start, n, 0);
                return start;
            }
        }
        if (fit(m.owner.items, n)) |start| return start;
        var any = false;
        for (&m.bins) |*b| {
            any = any or b.items.len != 0;
            b.clearRetainingCapacity();
        }
        if (any) {
            for (m.owner.items) |*item| if (item.* == binned) {
                item.* = 0;
            };
            m.trim();
            if (fit(m.owner.items, n)) |start| return start;
        }
        return @intCast(m.owner.items.len);
    }
    fn free(m: *RunModel, start: u32, len: u32) !void {
        if (len <= Runs.bin_max and start + len != m.owner.items.len) return m.binRun(start, len);
        m.mark(start, len, 0);
        m.trim();
    }
};

/// The run pool against a model: who owns each item below the end, which runs the bins hold, and
/// what each run holds.
fn runTrace(_: void, case: *shake.Case) anyerror!void {
    var p = try runs();
    defer p.deinit();
    const gpa = t.allocator;
    var model: RunModel = .{};
    defer model.deinit();
    const Live = struct { run: Runs.Run, id: u32 };
    var live: std.ArrayList(Live) = .empty;
    defer live.deinit(gpa);
    var next_id: u32 = 1;
    for (0..160) |_| {
        switch (shake.gen.intRange(case.source, u8, 0, 9)) {
            0...3 => {
                // Lengths on both sides of `run_bin_max`.
                const n = shake.gen.intRange(case.source, u32, 0, Runs.bin_max + 16);
                if (n == 0) {
                    try t.expectEqual(@as(u32, 0), (try p.alloc(0)).len);
                    continue;
                }
                const expected = try model.alloc(n);
                const run = try p.alloc(n);
                try t.expectEqual(expected, run.start.raw());
                try claim(&model.owner, run, next_id);
                @memset(p.slice(run), next_id);
                try live.append(gpa, .{ .run = run, .id = next_id });
                next_id += 1;
            },
            4...6 => if (live.items.len != 0) {
                const gone = live.swapRemove(shake.gen.intRange(case.source, usize, 0, live.items.len - 1));
                p.free(gone.run);
                try model.free(gone.run.start.raw(), gone.run.len);
            },
            7, 8 => if (live.items.len != 0) {
                const at = shake.gen.intRange(case.source, usize, 0, live.items.len - 1);
                const old = live.items[at].run;
                const n = shake.gen.intRange(case.source, u32, 1, Runs.bin_max + 16);
                const start = old.start.raw();
                const after = start + old.len;
                const owner = model.owner.items;
                var expected: u32 = start;
                if (n < old.len) {
                    // The tail joins at once.
                    model.mark(start + n, old.len - n, 0);
                    model.trim();
                } else if (n > old.len and after != owner.len and gap(owner, after) < n - old.len) {
                    expected = try model.alloc(n);
                    // The new run is claimed below; the old one freed after it is allocated.
                }
                const run = try p.realloc(old, n);
                try t.expectEqual(expected, run.start.raw());
                if (expected != start) {
                    try claim(&model.owner, run, live.items[at].id);
                    try model.free(start, old.len);
                } else {
                    model.mark(start, @min(n, old.len), 0);
                    try claim(&model.owner, run, live.items[at].id);
                }
                for (p.slice(run)[0..@min(n, old.len)]) |item| try t.expectEqual(live.items[at].id, item);
                @memset(p.slice(run), live.items[at].id);
                live.items[at].run = run;
            },
            9 => if (shake.gen.intRange(case.source, u8, 0, 7) == 0) {
                p.recycleAll();
                model.reset();
                live.clearRetainingCapacity();
            },
            else => unreachable,
        }
        var used: usize = 0;
        for (live.items) |entry| {
            used += entry.run.len;
            for (p.slice(entry.run)) |item| try t.expectEqual(entry.id, item);
        }
        try t.expectEqual(used, p.used());
        try t.expectEqual(model.owner.items.len, p.aegis_items.len);
        // A bit for each free item, binned or joined, and none for a live one or past the end.
        for (p.aegis_freed.words, 0..) |word, i| {
            var expected: u64 = 0;
            for (0..64) |k| {
                const item = i * 64 + k;
                if (item >= model.owner.items.len) break;
                const owner = model.owner.items[item];
                if (owner == 0 or owner == RunModel.binned) expected |= @as(u64, 1) << @intCast(k);
            }
            try t.expectEqual(expected, word);
        }
    }
}

/// First fit over the joined spans: the lowest gap of free, unbinned items holding `n`.
fn fit(owner: []const u32, n: u32) ?u32 {
    var start: usize = 0;
    while (start < owner.len) {
        if (owner[start] != 0) {
            start += 1;
            continue;
        }
        const len = gap(owner, start);
        if (len >= n) return @intCast(start);
        start += len;
    }
    return null;
}

fn gap(owner: []const u32, start: usize) usize {
    var end = start;
    while (end < owner.len and owner[end] == 0) end += 1;
    return end - start;
}

fn claim(owner: *std.ArrayList(u32), run: Runs.Run, id: u32) !void {
    const end = run.start.raw() + run.len;
    if (owner.items.len < end) try owner.appendNTimes(t.allocator, 0, end - owner.items.len);
    for (owner.items[run.start.raw()..end]) |*item| {
        try t.expectEqual(@as(u32, 0), item.*);
        item.* = id;
    }
}

test "RunPool generated traces of allocs, reallocs, frees and recycles agree with a model of its bins and its tree" {
    try shake.check(t.allocator, {}, runTrace, .{ .cases = 512, .seed = 0x2b9 });
}

/// Growth only when nothing joined fits: whenever an allocation reaches past the end, every free
/// gap below it, binned runs counted as free, is shorter than the run.
fn growthTrace(_: void, case: *shake.Case) anyerror!void {
    var p = try runs();
    defer p.deinit();
    const gpa = t.allocator;
    var live: std.ArrayList(Runs.Run) = .empty;
    defer live.deinit(gpa);
    var stream = shake.gen.int(case.source, u64);
    for (0..2048) |_| {
        stream = churnNext(stream);
        if (live.items.len != 0 and stream >> 62 != 0) {
            p.free(live.swapRemove((stream >> 20) % live.items.len));
            continue;
        }
        const n: u32 = @intCast(1 + (stream >> 40) % (2 * Runs.bin_max));
        const end = p.aegis_items.len;
        var taken: std.bit_set.Dynamic = try .initEmpty(gpa, end);
        defer taken.deinit(gpa);
        for (live.items) |run| taken.setRangeValue(.{ .start = run.start.raw(), .end = run.start.raw() + run.len }, true);
        const run = try p.alloc(n);
        try live.append(gpa, run);
        if (run.start.raw() + n <= end) continue;
        // It reached past the end: no joined free span held it.
        var at: usize = 0;
        while (at < end) {
            if (taken.isSet(at)) {
                at += 1;
                continue;
            }
            var stop = at;
            while (stop < end and !taken.isSet(stop)) stop += 1;
            try t.expect(stop - at < n);
            at = stop;
        }
    }
}
test "RunPool grows only when no joined free span holds the run" {
    try shake.check(t.allocator, {}, growthTrace, .{ .cases = 64, .seed = 0x6e0 });
}

/// At a program's sizes: thousands of live runs of up to 64 items, one freed and one allocated in
/// turn for long enough that nodes join after keys moved up, so the free spans' tree is levels deep and its nodes split, borrow and join. Each run
/// holds its id, so two runs given the same items read each other's; the items in runs are
/// counted against what the pool says it holds.
fn churnTrace(_: void, case: *shake.Case) anyerror!void {
    var p = try runs();
    defer p.deinit();
    const gpa = t.allocator;
    const Live = struct { run: Runs.Run, id: u32 };
    var live: std.ArrayList(Live) = .empty;
    defer live.deinit(gpa);
    var next_id: u32 = 1;
    var used: usize = 0;
    const count = shake.gen.intRange(case.source, usize, 512, 4096);
    // Tens of thousands of steps are more than a case's bytes hold: one drawn seed drives them,
    // as a program's churn would.
    var stream = shake.gen.int(case.source, u64);
    for (0..count) |_| {
        stream = churnNext(stream);
        const run = try p.alloc(churnLength(stream));
        @memset(p.slice(run), next_id);
        try live.append(gpa, .{ .run = run, .id = next_id });
        used += run.len;
        next_id += 1;
    }
    for (0..1 << 16) |step| {
        stream = churnNext(stream);
        const at = (stream >> 20) % live.items.len;
        p.free(live.items[at].run);
        used -= live.items[at].run.len;
        const run = try p.alloc(churnLength(stream));
        @memset(p.slice(run), next_id);
        live.items[at] = .{ .run = run, .id = next_id };
        used += run.len;
        next_id += 1;
        if (step % 512 != 511) continue;
        for (live.items) |entry| for (p.slice(entry.run)) |item| try t.expectEqual(entry.id, item);
        try t.expectEqual(used, p.used());
    }
}

test "RunPool churn at a program's sizes keeps every run its own and its free spans found" {
    try shake.check(t.allocator, {}, churnTrace, .{ .cases = 8, .seed = 0x4096 });
}

/// The churn's next draw: a full-period linear congruential step.
fn churnNext(state: u64) u64 {
    return state *% 6364136223846793005 +% 1442695040888963407;
}

/// A run's length from a draw: 1 to 64 items.
fn churnLength(state: u64) u32 {
    return @intCast(1 + (state >> 50) % 64); // safe: at most 64
}
