//! Walking pools and dense maps, values built in place, and compact keys.
const std = @import("std");
const shake = @import("shakedown");
const root = @import("../root.zig");
const h = root.handle;
const own = root.own;
const Region = root.Region;
const t = std.testing;
const Tag = struct {};
fn ignore(_: *u32) void {}

const Keys = h.SlotPool(u32, Tag, .{ .generation = u64 });
const Compact = h.SlotPool(u32, Tag, .{ .generation = u32, .compact = true });
const Dense = h.DenseSlotMap(u32, Tag);

fn reserved() !Region {
    return Region.reserve(.init(1 << 20));
}
fn instance() h.Instance {
    return .{ .namespace = 7, .serial = 1 };
}
fn made(comptime Map: type) !Map {
    if (Map == Dense) return .init(.{ .slots = try reserved(), .values = try reserved(), .keys = try reserved() }, instance());
    if (Map == Compact) return .init(try reserved());
    return .init(try reserved(), instance());
}

/// Whether a value is a multiple of the number it is asked with.
fn divides(by: u32, _: anytype, value: *u32) bool {
    return value.* % by == 0;
}
fn dividesKey(comptime Map: type) fn (u32, Map.Key, *u32) bool {
    return struct {
        fn keep(by: u32, key: Map.Key, value: *u32) bool {
            return divides(by, key, value);
        }
    }.keep;
}

/// The keys and values a map holds, as its own walk gives them.
fn expectWalk(map: anytype, keys: []const @TypeOf(map.*).Key, values: []const u32) !void {
    const Map = @TypeOf(map.*);
    var met: usize = 0;
    if (Map == Dense) {
        for (map.keys(), map.items()) |key, *value| {
            try expectMet(keys, values, key, value.*);
            try t.expectEqual(value, try map.get(key));
            met += 1;
        }
    } else {
        var walk = map.iterator();
        var reading = map.iteratorConst();
        while (walk.next()) |entry| {
            try expectMet(keys, values, entry.key, entry.value.*);
            try t.expectEqual(entry.value, try map.get(entry.key));
            const same = reading.next().?;
            try t.expectEqual(entry.key, same.key);
            try t.expectEqual(@as(*const u32, entry.value), same.value);
            met += 1;
        }
        try t.expect(reading.next() == null and walk.next() == null);
    }
    try t.expectEqual(values.len, met);
    try t.expectEqual(values.len, map.len());
}
fn expectMet(keys: anytype, values: []const u32, key: @TypeOf(keys[0]), value: u32) !void {
    for (keys, values) |known, expected| {
        if (std.meta.eql(known, key)) return t.expectEqual(expected, value);
    }
    return error.UnknownKey;
}

fn walked(comptime Map: type) fn (void, *shake.Case) anyerror!void {
    return struct {
        fn run(_: void, c: *shake.Case) anyerror!void {
            var map = try made(Map);
            defer map.deinit(ignore);
            var keys: std.ArrayList(Map.Key) = .empty;
            defer keys.deinit(t.allocator);
            var values: std.ArrayList(u32) = .empty;
            defer values.deinit(t.allocator);
            for (0..64) |_| {
                switch (shake.gen.intRange(c.source, u8, 0, 7)) {
                    0...4 => {
                        const value = shake.gen.intRange(c.source, u32, 0, 1000);
                        var given = value;
                        try keys.append(t.allocator, try map.insert(&given));
                        try values.append(t.allocator, value);
                    },
                    5, 6 => if (keys.items.len != 0) {
                        const at = shake.gen.intRange(c.source, usize, 0, keys.items.len - 1);
                        const key = keys.swapRemove(at);
                        var out: u32 = undefined;
                        try map.remove(key, &out);
                        try t.expectEqual(values.swapRemove(at), out);
                        try t.expect(!map.contains(key));
                    },
                    else => {
                        const by = shake.gen.intRange(c.source, u32, 1, 4);
                        map.retain(by, dividesKey(Map), ignore);
                        var i: usize = keys.items.len;
                        while (i != 0) {
                            i -= 1;
                            if (values.items[i] % by == 0) continue;
                            try t.expect(!map.contains(keys.swapRemove(i)));
                            _ = values.swapRemove(i);
                        }
                    },
                }
                try expectWalk(&map, keys.items, values.items);
            }
        }
    }.run;
}

test "a walk meets each live value once with its key, and retain keeps what its predicate keeps" {
    inline for (.{ Keys, Compact, Dense }) |Map| try shake.check(t.allocator, {}, walked(Map), .{ .cases = 128, .seed = 0xa81 });
}

test "a pool's walk may remove the value it stands on" {
    var pool = try made(Keys);
    defer pool.deinit(ignore);
    for (0..5) |i| {
        var value: u32 = @intCast(i);
        _ = try pool.insert(&value);
    }
    var walk = pool.iterator();
    var met: u32 = 0;
    while (walk.next()) |entry| : (met += 1) {
        try t.expectEqual(met, entry.value.*);
        var out: u32 = undefined;
        try pool.remove(entry.key, &out);
    }
    try t.expectEqual(@as(u32, 5), met);
    try t.expectEqual(@as(usize, 0), pool.len());
}

var cleaned: u32 = 0;
const Resource = struct {
    id: u32,
    fn drop(_: *Resource) void {
        cleaned += 1;
    }
};
const Owner = own.Owned(Resource, Resource.drop);

test "retain cleans what it drops once, an owner moved by its own move" {
    const Pool = h.SlotPool(Owner, Tag, .{ .generation = u64 });
    const Map = h.DenseSlotMap(Owner, Tag);
    const Drop = struct {
        fn pool(_: void, _: Pool.Key, owner: *Owner) bool {
            return owner.borrow().id == 1;
        }
        fn map(_: void, _: Map.Key, owner: *Owner) bool {
            return owner.borrow().id == 1;
        }
    };
    cleaned = 0;
    var pool = try Pool.init(try reserved(), instance());
    var map = try Map.init(.{ .slots = try reserved(), .values = try reserved(), .keys = try reserved() }, instance());
    for (0..3) |i| {
        var owner = Owner.init(.{ .id = @intCast(i) });
        _ = try pool.insert(&owner);
        owner = Owner.init(.{ .id = @intCast(i) });
        _ = try map.insert(&owner);
    }
    pool.retain({}, Drop.pool, Owner.deinit);
    try t.expectEqual(@as(u32, 2), cleaned);
    map.retain({}, Drop.map, Owner.deinit);
    try t.expectEqual(@as(u32, 4), cleaned);
    try t.expectEqual(@as(u32, 1), map.items()[0].borrow().id);
    pool.deinit(Owner.deinit);
    map.deinit(Owner.deinit);
    try t.expectEqual(@as(u32, 6), cleaned);
}

/// A value that keeps its own key, which only a maker that is given the key can write.
const Named = struct {
    const Pool = h.SlotPool(Named, Tag, .{ .generation = u64 });
    self: Pool.Key,
    value: u32,
    fn build(value: u32, key: Pool.Key, at: *Named) void {
        at.* = .{ .self = key, .value = value };
    }
    /// Writes, then fails, and leaves the key it was given where the test finds it.
    fn fail(seen: *Pool.Key, key: Pool.Key, at: *Named) error{Late}!void {
        at.value = 0x5a5a5a5a;
        seen.* = key;
        return error.Late;
    }
    fn drop(_: *Named) void {}
};

test "a value built in place knows its own key, and one whose maker fails leaves nothing but a dead key" {
    const Pool = Named.Pool;
    var pool = try Pool.init(try reserved(), instance());
    defer pool.deinit(Named.drop);
    const key = try pool.insertInPlace(@as(u32, 5), Named.build);
    const value = try pool.get(key);
    try t.expectEqual(@as(u32, 5), value.value);
    try t.expectEqual(key, value.self);
    comptime std.debug.assert(Pool.InsertInPlaceError(Named.build) == Region.Error);

    var seen: Pool.Key = undefined;
    try t.expectError(error.Late, pool.insertInPlace(&seen, Named.fail));
    try t.expect(!pool.contains(seen));
    try t.expectEqual(@as(usize, 1), pool.len());
    for (std.mem.asBytes(&pool.aegis_slots[seen.index].value)) |byte| try t.expectEqual(@as(u8, 0), byte);
    // The slot serves the next value, under a new generation.
    const next = try pool.insertInPlace(@as(u32, 6), Named.build);
    try t.expectEqual(seen.index, next.index);
    try t.expect(next.generation != seen.generation);
}

test "a dense map builds in place too, and a failed maker leaves its order and keys as they were" {
    const Maker = struct {
        fn build(value: u32, _: Dense.Key, at: *u32) void {
            at.* = value;
        }
        fn fail(seen: *Dense.Key, key: Dense.Key, at: *u32) error{Late}!void {
            at.* = 0x5a5a5a5a;
            seen.* = key;
            return error.Late;
        }
    };
    var map = try made(Dense);
    defer map.deinit(ignore);
    comptime std.debug.assert(Dense.InsertInPlaceError(Maker.build) == Region.Error);
    const first = try map.insertInPlace(@as(u32, 5), Maker.build);
    var seen: Dense.Key = undefined;
    try t.expectError(error.Late, map.insertInPlace(&seen, Maker.fail));
    try t.expect(!map.contains(seen));
    try t.expectEqualSlices(u32, &.{5}, map.items());
    try t.expectEqual(@as(u32, 0), map.aegis_values[1]);
    const second = try map.insertInPlace(@as(u32, 6), Maker.build);
    try t.expectEqualSlices(u32, &.{ 5, 6 }, map.items());
    try t.expectEqualSlices(Dense.Key, &.{ first, second }, map.keys());
}

/// Links each value to the one its maker inserts from inside, in the same pool.
const Tree = struct {
    const Pool = h.SlotPool(Node, Tag, .{ .generation = u32, .compact = true });
    const Node = struct { depth: u32, child: Pool.OptionalHandle = .none };
    pool: Pool,
    fn grow(self: *Tree, _: Pool.Key, node: *Node) Region.Error!void {
        node.* = .{ .depth = 0 };
        node.child = .some(try self.pool.insertInPlace(self, sprout));
    }
    fn sprout(_: *Tree, _: Pool.Key, node: *Node) void {
        node.* = .{ .depth = 1 };
    }
    fn drop(_: *Node) void {}
};

test "a maker may insert into the pool it builds in" {
    var tree: Tree = .{ .pool = Tree.Pool.init(try reserved()) };
    defer tree.pool.deinit(Tree.drop);
    const top = try tree.pool.insertInPlace(&tree, Tree.grow);
    const child = (try tree.pool.get(top)).child.unwrap().?;
    try t.expectEqual(@as(u32, 1), (try tree.pool.get(child)).depth);
    try t.expectEqual(@as(usize, 2), tree.pool.len());
}

test "a compact key is 8 bytes, goes out as an integer and comes back, and a stale one is refused" {
    comptime std.debug.assert(@sizeOf(Compact.Key) == 8);
    comptime std.debug.assert(@sizeOf(Compact.OptionalHandle) == 8);
    var pool = try made(Compact);
    defer pool.deinit(ignore);
    var value: u32 = 7;
    const first = try pool.insert(&value);
    value = 8;
    const second = try pool.insert(&value);
    // The position in the low half and the generation, which starts at 1, in the high one.
    try t.expectEqual(@as(u64, 1 << 32), first.raw());
    try t.expectEqual(@as(u64, (1 << 32) | 1), second.raw());
    try t.expect(first.eql(try Compact.Key.fromRaw(first.raw())) and !first.eql(second));
    try t.expectEqual(second, try pool.handleOf(try pool.get(second)));
    var out: u32 = undefined;
    try pool.remove(first, &out);
    try t.expectError(error.InvalidKey, pool.get(first));
    value = 9;
    const reused = try pool.insert(&value);
    try t.expectEqual(@as(u64, 2 << 32), reused.raw());
    try t.expectError(error.InvalidKey, pool.getConst(try Compact.Key.fromRaw(first.raw())));
    // No generation, so no key: zero, and a bare position.
    try t.expectError(error.InvalidKey, Compact.Key.fromRaw(0));
    try t.expectError(error.InvalidKey, Compact.Key.fromRaw(1));
    // A key of a slot the pool never had.
    try t.expect(!pool.contains(try Compact.Key.fromRaw((1 << 32) | 0xffff_ffff)));
    const none: Compact.OptionalHandle = .none;
    try t.expectEqual(@as(?Compact.Key, null), none.unwrap());
    try t.expectEqual(@as(?Compact.Key, reused), Compact.OptionalHandle.some(reused).unwrap());
}

test "a compact pool ends at the last position its keys hold" {
    const Few = h.SlotPool(u8, Tag, .{ .generation = u60, .compact = true }); // 4 bits of position
    var pool = Few.init(try reserved());
    defer pool.deinit(struct {
        fn drop(_: *u8) void {}
    }.drop);
    for (0..16) |i| {
        var value: u8 = @intCast(i);
        const key = try pool.insert(&value);
        try t.expectEqual(i, key.index);
    }
    var value: u8 = 16;
    try t.expectError(error.LimitExceeded, pool.insert(&value));
    try t.expectEqual(@as(u8, 16), value);
}

test "a secondary map keeps values under compact keys" {
    var pool = try made(Compact);
    defer pool.deinit(ignore);
    var names = h.SecondaryMap(Compact, u32).init(t.allocator, try reserved());
    defer names.deinit(ignore);
    var value: u32 = 1;
    const key = try pool.insert(&value);
    value = 100;
    try names.put(&pool, key, &value);
    try t.expectEqual(@as(u32, 100), (try names.get(&pool, key)).*);
    try pool.remove(key, &value);
    try t.expectError(error.InvalidKey, names.get(&pool, key));
}
