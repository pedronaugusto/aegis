//! The bounded map, set and priority queue beside plain models of what they hold.
const std = @import("std");
const shake = @import("shakedown");
const root = @import("../root.zig");
const b = root.bounded;
const own = root.own;
const t = std.testing;

fn nothing(_: *u32) void {}

/// Hashes to few values, so keys share slots, run into each other and wrap past the table's end.
const Crowded = struct {
    pub fn hash(_: Crowded, key: u8) u64 {
        return if (key % 3 == 0) std.math.maxInt(u64) else key % 2;
    }
    pub fn eql(_: Crowded, x: u8, y: u8) bool {
        return x == y;
    }
};

/// A list of pairs in the order the map documents.
const Model = struct {
    keys: [8]u8 = undefined,
    values: [8]u32 = undefined,
    used: usize = 0,
    fn find(self: *const Model, key: u8) ?usize {
        return std.mem.findScalar(u8, self.keys[0..self.used], key);
    }
    fn add(self: *Model, key: u8, value: u32) void {
        self.keys[self.used] = key;
        self.values[self.used] = value;
        self.used += 1;
    }
    fn drop(self: *Model, at: usize) void {
        self.used -= 1;
        self.keys[at] = self.keys[self.used];
        self.values[at] = self.values[self.used];
    }
};

fn mapTrace(comptime Context: type, comptime N: usize) fn (void, *shake.Case) anyerror!void {
    return struct {
        fn run(_: void, c: *shake.Case) anyerror!void {
            var map: b.Map(u8, u32, N, Context) = .init;
            var set: b.Set(u8, N, Context) = .init;
            var model: Model = .{};
            for (0..128) |_| {
                const key = shake.gen.intRange(c.source, u8, 0, 12);
                const value = shake.gen.int(c.source, u32);
                const at = model.find(key);
                const full = model.used == N;
                switch (shake.gen.intRange(c.source, u8, 0, 4)) {
                    0, 1 => {
                        if (at != null) {
                            try t.expectError(error.AlreadyPresent, map.insert(key, value));
                            try t.expectEqual(false, try set.insert(key));
                        } else if (full) {
                            try t.expectError(error.Full, map.insert(key, value));
                            try t.expectError(error.Full, set.insert(key));
                        } else {
                            try map.insert(key, value);
                            try t.expectEqual(true, try set.insert(key));
                            model.add(key, value);
                        }
                    },
                    2 => {
                        try t.expectEqual(@as(?u32, if (at) |i| model.values[i] else null), map.remove(key));
                        try t.expectEqual(at != null, set.remove(key));
                        if (at) |i| model.drop(i);
                    },
                    3 => if (at) |i| {
                        try t.expectEqual(@as(?u32, model.values[i]), try map.overwrite(key, value));
                        model.values[i] = value;
                    } else if (full) {
                        try t.expectError(error.Full, map.overwrite(key, value));
                    } else {
                        try t.expectEqual(@as(?u32, null), try map.overwrite(key, value));
                        try t.expect(try set.insert(key));
                        model.add(key, value);
                    },
                    else => if (at) |i| {
                        try t.expectEqual(model.values[i], (try map.getOrInsert(key, value)).*);
                    } else if (full) {
                        try t.expectError(error.Full, map.getOrInsert(key, value));
                    } else {
                        (try map.getOrInsert(key, 0)).* = value;
                        try t.expect(try set.insert(key));
                        model.add(key, value);
                    },
                }
                try expectSame(&map, &set, &model, N);
            }
            map.clear(nothing);
            set.clear();
            model.used = 0;
            try expectSame(&map, &set, &model, N);
        }
    }.run;
}

fn expectSame(map: anytype, set: anytype, model: *const Model, capacity: usize) !void {
    try t.expectEqualSlices(u8, model.keys[0..model.used], map.keys());
    try t.expectEqualSlices(u32, model.values[0..model.used], map.constValues());
    try t.expectEqualSlices(u8, map.keys(), set.keys());
    try t.expectEqual(model.used == capacity, map.isFull());
    for (0..13) |key| {
        const at = model.find(@intCast(key));
        try t.expectEqual(at != null, map.contains(@intCast(key)));
        try t.expectEqual(at != null, set.contains(@intCast(key)));
        const held = map.getConst(@intCast(key));
        if (at) |i| try t.expectEqual(model.values[i], held.?.*) else try t.expect(held == null);
    }
}

test "a bounded map and set hold what a list of pairs holds, for keys that collide and keys that do not" {
    const Auto = std.hash_map.AutoContext(u8);
    inline for (.{ mapTrace(Crowded, 8), mapTrace(Crowded, 1), mapTrace(Auto, 8), mapTrace(Auto, 5) }) |run|
        try shake.check(t.allocator, {}, run, .{ .cases = 128, .seed = 0xa73 });
}

test "a bounded map takes text, an id and a context with state as keys" {
    var words: b.Map([]const u8, u32, 4, std.hash_map.StringContext) = .init;
    for ([_][]const u8{ "to", "be", "or", "not", "to", "be" }) |word| (try words.getOrInsert(word, 0)).* += 1;
    try t.expectEqual(@as(u32, 2), words.get("to").?.*);
    try t.expectEqual(@as(u32, 1), words.get("not").?.*);
    try t.expectError(error.Full, words.getOrInsert("that", 0));

    const Id = root.id.Id(struct {}, u32);
    var ids: b.Map(Id, u8, 2, Id.Context) = .init;
    try ids.insert(.fromRaw(7), 1);
    try t.expectEqual(@as(?u8, 1), ids.remove(.fromRaw(7)));

    const Seeded = struct {
        seed: u64,
        pub fn hash(self: @This(), key: u32) u64 {
            return std.hash.Wyhash.hash(self.seed, std.mem.asBytes(&key));
        }
        pub fn eql(_: @This(), x: u32, y: u32) bool {
            return x == y;
        }
    };
    var seeded: b.Set(u32, 3, Seeded) = .initContext(.{ .seed = 99 });
    try t.expect(try seeded.insert(5));
    try t.expect(seeded.contains(5) and !seeded.contains(6));
}

var cleaned: u32 = 0;
const Resource = struct {
    id: u32,
    fn drop(_: *Resource) void {
        cleaned += 1;
    }
};
const Owner = own.Owned(Resource, Resource.drop);

test "a bounded map moves its owners by their own move and cleans each once" {
    cleaned = 0;
    var map: b.Map(u8, Owner, 3, Crowded) = .init;
    for ([_]u8{ 1, 2, 3 }) |key| {
        var owner = Owner.init(.{ .id = key });
        try map.insertFrom(key, &owner);
    }
    var other = Owner.init(.{ .id = 9 });
    try t.expectError(error.AlreadyPresent, map.insertFrom(1, &other));
    try t.expectError(error.Full, map.insertFrom(4, &other));
    var out: Owner = undefined;
    try t.expect(try map.overwriteFrom(2, &other, &out));
    try t.expectEqual(@as(u32, 2), out.borrow().id);
    out.deinit();
    try t.expectError(error.Missing, map.removeInto(7, &out));
    try map.removeInto(1, &out); // the last entry, key 3, takes its place
    try t.expectEqual(@as(u32, 1), out.borrow().id);
    out.deinit();
    try t.expectEqual(@as(u32, 3), map.get(3).?.borrow().id);
    try t.expectEqual(@as(u32, 9), map.get(2).?.borrow().id);
    var late = Owner.init(.{ .id = 4 });
    try t.expect(!try map.overwriteFrom(4, &late, &out));
    try t.expectEqual(@as(u32, 2), cleaned);
    map.deinit(Owner.deinit);
    try t.expectEqual(@as(u32, 5), cleaned);
}

const Least = struct {
    pub fn compare(_: Least, x: *const u32, y: *const u32) std.math.Order {
        return std.math.order(x.*, y.*);
    }
};

fn queueTrace(_: void, c: *shake.Case) anyerror!void {
    const room = 7;
    var queue: b.PriorityQueue(u32, room, Least) = .init;
    var model: std.ArrayList(u32) = .empty; // sorted, the greatest first
    defer model.deinit(t.allocator);
    for (0..128) |_| {
        if (shake.gen.boolean(c.source)) {
            const value = shake.gen.intRange(c.source, u32, 0, 9);
            if (model.items.len == room) {
                try t.expectError(error.Full, queue.push(value));
            } else {
                try queue.push(value);
                try model.append(t.allocator, value);
                std.mem.sort(u32, model.items, {}, std.sort.desc(u32));
            }
        } else try t.expectEqual(model.pop(), queue.pop());
        try t.expectEqual(model.items.len, queue.len());
        if (model.items.len == 0) {
            try t.expectError(error.Empty, queue.peek());
        } else {
            try t.expectEqual(model.items[model.items.len - 1], (try queue.peek()).*);
            try t.expectEqual(queue.constItems()[0], (try queue.peek()).*);
        }
    }
}

test "a priority queue gives the least first, whatever came and went" {
    try shake.check(t.allocator, {}, queueTrace, .{ .cases = 256, .seed = 0xa74 });
}

test "a priority queue orders by its context's state and moves owners by their own move" {
    // Nearest to a point first.
    const Nearest = struct {
        to: i32,
        pub fn compare(self: @This(), x: *const i32, y: *const i32) std.math.Order {
            return std.math.order(@abs(x.* - self.to), @abs(y.* - self.to));
        }
    };
    var near: b.PriorityQueue(i32, 4, Nearest) = .initContext(.{ .to = 10 });
    for ([_]i32{ 0, 11, 30, 7 }) |value| try near.push(value);
    for ([_]i32{ 11, 7, 0, 30 }) |value| try t.expectEqual(@as(?i32, value), near.pop());

    const ByOwner = struct {
        pub fn compare(_: @This(), x: *const Owner, y: *const Owner) std.math.Order {
            return std.math.order(x.aegis_data.id, y.aegis_data.id);
        }
    };
    cleaned = 0;
    var queue: b.PriorityQueue(Owner, 5, ByOwner) = .init;
    for ([_]u32{ 4, 1, 5, 2, 3 }) |id| {
        var owner = Owner.init(.{ .id = id });
        try queue.pushFrom(&owner);
    }
    var spare = Owner.init(.{ .id = 0 });
    try t.expectError(error.Full, queue.pushFrom(&spare));
    spare.deinit();
    for ([_]u32{ 1, 2, 3 }) |id| {
        var out: Owner = undefined;
        try queue.popInto(&out);
        try t.expectEqual(id, out.borrow().id);
        out.deinit();
    }
    queue.deinit(Owner.deinit);
    try t.expectEqual(@as(u32, 6), cleaned);
}
