//! Lists named by an index type, and sets of such indexes.
const std = @import("std");
const shake = @import("shakedown");
const root = @import("../root.zig");
const h = root.handle;
const own = root.own;
const Region = root.Region;
const t = std.testing;
const Tag = struct {};
fn ignore(_: *u32) void {}

fn reserved() !Region {
    return Region.reserve(.init(1 << 20));
}

var cleaned: u32 = 0;
const Resource = struct {
    id: u32,
    fn drop(_: *Resource) void {
        cleaned += 1;
    }
};
const Owner = own.Owned(Resource, Resource.drop);

const Row = h.Index(Tag, u8);

test "an index list gives each value an index of its own type until the type or the region ends" {
    var list = h.IndexList(u32, Row).init(try reserved());
    defer list.deinit(ignore);
    for (0..255) |i| {
        const index = try list.append(@intCast(i * 3));
        try t.expectEqual(i, index.raw());
    }
    // 255 is the value `OptionalIndex` has no room for, and is never given.
    try t.expectError(error.LimitExceeded, list.append(0));
    try t.expectEqual(@as(usize, 255), list.len());
    const last: Row = try .from(254, list.len());
    try t.expectEqual(@as(u32, 762), list.get(last).*);
    try t.expectEqual(last, h.OptionalIndex(Tag, u8).some(last).unwrap().?);
    var walk = list.iterator();
    var reading = list.iteratorConst();
    var met: usize = 0;
    while (walk.next()) |entry| : (met += 1) {
        try t.expectEqual(met, entry.index.raw());
        try t.expectEqual(entry.value, list.get(entry.index));
        try t.expectEqual(@as(*const u32, entry.value), reading.next().?.value);
    }
    try t.expectEqual(@as(usize, 255), met);
    list.clear(ignore);
    try t.expectEqual(@as(usize, 0), list.itemsConst().len);
    try t.expectEqual(@as(u8, 0), (try list.append(1)).raw());

    var two: [2]u32 = undefined;
    var short = h.IndexList(u32, Row).init(.fixed(std.mem.asBytes(&two)));
    defer short.deinit(ignore);
    _ = try short.append(1);
    _ = try short.append(2);
    try t.expectError(error.LimitExceeded, short.append(3));
    try t.expectEqualSlices(u32, &.{ 1, 2 }, short.items());
}

test "an index list moves an owner in by its own move and cleans each once" {
    cleaned = 0;
    var list = h.IndexList(Owner, Row).init(try reserved());
    var owner = Owner.init(.{ .id = 3 });
    const index = try list.appendFrom(&owner);
    try t.expectEqual(@as(u32, 3), list.getConst(index).borrow().id);
    list.deinit(Owner.deinit);
    try t.expectEqual(@as(u32, 1), cleaned);
}

fn setTrace(_: void, c: *shake.Case) anyerror!void {
    const I = h.Index(Tag, u16);
    var set = h.IndexSet(I).init(try reserved());
    defer set.deinit();
    var oracle: [300]bool = @splat(false);
    for (0..128) |_| {
        const raw = shake.gen.intRange(c.source, u16, 0, oracle.len - 1);
        const index = try I.from(raw, oracle.len);
        const held = oracle[raw];
        switch (shake.gen.intRange(c.source, u8, 0, 9)) {
            0...5 => {
                try t.expectEqual(!held, try set.insert(index));
                oracle[raw] = true;
            },
            6...8 => {
                try t.expectEqual(held, set.remove(index));
                oracle[raw] = false;
            },
            else => {
                set.clear();
                oracle = @splat(false);
            },
        }
        try t.expectEqual(oracle[raw], set.contains(index));
        var walk = set.iterator();
        var met: usize = 0;
        for (oracle, 0..) |in, i| if (in) {
            try t.expectEqual(i, walk.next().?.raw());
            met += 1;
        };
        try t.expectEqual(@as(?I, null), walk.next());
        try t.expectEqual(met, set.len());
    }
}

test "an index set agrees with a table of flags and walks upward" {
    try shake.check(t.allocator, {}, setTrace, .{ .cases = 128, .seed = 0xa82 });
}

test "an index set takes no index past its region, and one of a narrow type fits a word" {
    const Far = h.Index(Tag, u64);
    var words: [2]usize = undefined;
    var set = h.IndexSet(Far).init(.fixed(std.mem.asBytes(&words)));
    defer set.deinit();
    const bits = @bitSizeOf(usize);
    try t.expect(try set.insert(try .from((2 * bits) - 1, std.math.maxInt(usize))));
    try t.expectError(error.LimitExceeded, set.insert(try .from(2 * bits, std.math.maxInt(usize))));
    const furthest: Far = @fromBackingInt(std.math.maxInt(u64));
    try t.expectError(error.LimitExceeded, set.insert(furthest));
    try t.expect(!set.contains(furthest) and !set.remove(furthest));
    try t.expectEqual(@as(usize, 1), set.len());

    const Narrow = h.Index(Tag, u3);
    var small = h.IndexSet(Narrow).init(try reserved());
    defer small.deinit();
    try t.expect(try small.insert(try .from(7, 8)));
    var walk = small.iterator();
    try t.expectEqual(@as(u3, 7), walk.next().?.raw());
}
