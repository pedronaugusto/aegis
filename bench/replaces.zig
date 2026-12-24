//! aegis's containers against the std ones a `.replaces` entry would send a program from: a pool of one
//! type (`std.heap.MemoryPool` against `handle.SlotPool`), runs of one type (a slice allocated and freed
//! per run against `handle.RunPool`), a map keyed by issued ids (`std.AutoHashMapUnmanaged` against
//! `handle.DenseSlotMap`) and a map keyed by another map's handles (`std.AutoHashMapUnmanaged` against
//! `handle.SecondaryMap`). Each is a churn over a working set of `live` entries: one leaves, one comes,
//! and one elsewhere in the set is read. An entry lands in `lint_rules` only where aegis's side wins.
const std = @import("std");
const ab = @import("ab");
const aegis = @import("aegis");
const h = aegis.handle;
const Region = aegis.Region;
const Io = std.Io;

const iterations = 2_000_000;
const names = [_][]const u8{ "memory_pool", "runs", "handle_map", "secondary_map" };

/// Entries alive at once.
const live = 4096;
/// The longest run, in items.
const longest_run = 64;
const Tag = struct {};
/// A map's value: four words, as a handle's record often is.
const Value = [4]u64;

const Slots = h.SlotPool(u64, Tag, .{});
const Runs = h.RunPool(u32, Tag);
const Dense = h.DenseSlotMap(Value, Tag);
const Keys = h.SlotPool(u32, Tag, .{ .generation = u64 });
const Secondary = h.SecondaryMap(Keys, u64);

fn ignoreValue(_: *Value) void {}
fn ignoreWord(_: *u64) void {}
fn ignoreKey(_: *u32) void {}

fn reserved() !Region {
    return Region.reserve(.init(256 << 20));
}

fn instance() h.Instance {
    return .{ .namespace = 1, .serial = 1 };
}

/// A cheap deterministic stream: which entry leaves, which is read, how long a run is.
fn advance(state: u64) u64 {
    return state *% 6364136223846793005 +% 1442695040888963407;
}

/// The live entry these bits of the stream name.
fn entry(bits: u64) usize {
    return @intCast(bits % live); // safe: below `live`
}

noinline fn measure(comptime wrapped: bool, comptime name: []const u8, io: Io, count: usize) !f64 {
    const gpa = std.heap.smp_allocator;
    if (comptime std.mem.eql(u8, name, "memory_pool")) return if (wrapped) slotPool(io, count) else memoryPool(gpa, io, count);
    if (comptime std.mem.eql(u8, name, "runs")) return if (wrapped) runPool(io, count) else allocatedRuns(gpa, io, count);
    if (comptime std.mem.eql(u8, name, "handle_map")) return if (wrapped) denseMap(io, count) else idMap(gpa, io, count);
    return if (wrapped) secondaryMap(gpa, io, count) else keyedMap(gpa, io, count);
}

fn perOp(io: Io, start: Io.Timestamp, count: usize, accumulator: u64) f64 {
    const elapsed = start.durationTo(Io.Clock.awake.now(io)).nanoseconds;
    std.mem.doNotOptimizeAway(accumulator);
    return @as(f64, @floatFromInt(elapsed)) / @as(f64, @floatFromInt(count));
}

fn memoryPool(gpa: std.mem.Allocator, io: Io, count: usize) !f64 {
    var pool: std.heap.MemoryPool(u64) = .empty;
    defer pool.deinit(gpa);
    var items: [live]*u64 = undefined;
    for (&items, 0..) |*item, i| {
        item.* = try pool.create(gpa);
        item.*.* = i;
    }
    var stream: u64 = 0x5eed;
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        pool.destroy(items[out]);
        items[out] = try pool.create(gpa);
        items[out].* = i;
        accumulator +%= items[entry(stream >> 40)].*;
    }
    return perOp(io, start, count, accumulator);
}

fn slotPool(io: Io, count: usize) !f64 {
    var pool: Slots = .init(try reserved());
    defer pool.deinit();
    var items: [live]Slots.Handle = undefined;
    for (&items, 0..) |*item, i| item.* = try pool.alloc(i);
    var stream: u64 = 0x5eed;
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        pool.free(items[out]);
        items[out] = try pool.alloc(i);
        accumulator +%= pool.get(items[entry(stream >> 40)]).*;
    }
    return perOp(io, start, count, accumulator);
}

fn runLength(stream: u64) u32 {
    return @intCast(1 + (stream >> 50) % longest_run); // safe: at most `longest_run`
}

fn allocatedRuns(gpa: std.mem.Allocator, io: Io, count: usize) !f64 {
    var runs: [live][]u32 = undefined;
    var stream: u64 = 0x5eed;
    for (&runs) |*run| {
        stream = advance(stream);
        run.* = try gpa.alloc(u32, runLength(stream));
    }
    defer for (runs) |run| gpa.free(run);
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        gpa.free(runs[out]);
        runs[out] = try gpa.alloc(u32, runLength(stream));
        runs[out][0] = @truncate(i);
        accumulator +%= runs[entry(stream >> 40)][0];
    }
    return perOp(io, start, count, accumulator);
}

fn runPool(io: Io, count: usize) !f64 {
    var pool: Runs = .init(try reserved(), try reserved());
    defer pool.deinit();
    var runs: [live]Runs.Run = undefined;
    var stream: u64 = 0x5eed;
    for (&runs) |*run| {
        stream = advance(stream);
        run.* = try pool.alloc(runLength(stream));
        pool.slice(run.*)[0] = 0;
    }
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        pool.free(runs[out]);
        runs[out] = try pool.alloc(runLength(stream));
        pool.slice(runs[out])[0] = @truncate(i);
        accumulator +%= pool.slice(runs[entry(stream >> 40)])[0];
    }
    return perOp(io, start, count, accumulator);
}

fn idMap(gpa: std.mem.Allocator, io: Io, count: usize) !f64 {
    var map: std.AutoHashMapUnmanaged(u64, Value) = .empty;
    defer map.deinit(gpa);
    var ids: [live]u64 = undefined;
    var next: u64 = 0;
    for (&ids) |*id| {
        id.* = next;
        try map.put(gpa, next, @splat(next));
        next += 1;
    }
    var stream: u64 = 0x5eed;
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        _ = map.remove(ids[out]);
        ids[out] = next;
        try map.put(gpa, next, @splat(i));
        next += 1;
        accumulator +%= map.getPtr(ids[entry(stream >> 40)]).?[0];
    }
    return perOp(io, start, count, accumulator);
}

fn denseMap(io: Io, count: usize) !f64 {
    var map: Dense = try .init(.{ .slots = try reserved(), .values = try reserved(), .keys = try reserved() }, instance());
    defer map.deinit(ignoreValue);
    var keys: [live]Dense.Key = undefined;
    for (&keys, 0..) |*key, i| {
        var value: Value = @splat(i);
        key.* = try map.insert(&value);
    }
    var stream: u64 = 0x5eed;
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        var gone: Value = undefined;
        try map.remove(keys[out], &gone);
        var value: Value = @splat(i);
        keys[out] = try map.insert(&value);
        accumulator +%= (try map.get(keys[entry(stream >> 40)]))[0];
    }
    return perOp(io, start, count, accumulator);
}

/// The primary map both secondary sides key by: `live` keys, replaced as the churn goes.
fn primary() !struct { Keys, [live]Keys.Key } {
    var keys: Keys = try .init(try reserved(), instance());
    var held: [live]Keys.Key = undefined;
    for (&held, 0..) |*key, i| {
        var value: u32 = @intCast(i); // safe: fewer than `live` keys
        key.* = try keys.insert(&value);
    }
    return .{ keys, held };
}

fn keyedMap(gpa: std.mem.Allocator, io: Io, count: usize) !f64 {
    var keys, var held = try primary();
    defer keys.deinit(ignoreKey);
    var map: std.AutoHashMapUnmanaged(Keys.Key, u64) = .empty;
    defer map.deinit(gpa);
    for (held, 0..) |key, i| try map.put(gpa, key, i);
    var stream: u64 = 0x5eed;
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        var gone: u32 = undefined;
        try keys.remove(held[out], &gone);
        _ = map.remove(held[out]);
        held[out] = try keys.insert(&gone);
        try map.put(gpa, held[out], i);
        accumulator +%= map.get(held[entry(stream >> 40)]).?;
    }
    return perOp(io, start, count, accumulator);
}

fn secondaryMap(gpa: std.mem.Allocator, io: Io, count: usize) !f64 {
    var keys, var held = try primary();
    defer keys.deinit(ignoreKey);
    var map: Secondary = .init(gpa, try reserved());
    defer map.deinit(ignoreWord);
    for (held, 0..) |key, i| {
        var value: u64 = i;
        try map.put(&keys, key, &value);
    }
    var stream: u64 = 0x5eed;
    var accumulator: u64 = 0;
    const start = Io.Clock.awake.now(io);
    for (0..count) |i| {
        stream = advance(stream);
        const out = entry(stream >> 20);
        var gone: u32 = undefined;
        try keys.remove(held[out], &gone);
        var old: u64 = undefined;
        try map.remove(held[out], &old);
        held[out] = try keys.insert(&gone);
        var value: u64 = i;
        try map.put(&keys, held[out], &value);
        accumulator +%= (try map.get(&keys, held[entry(stream >> 40)])).*;
    }
    return perOp(io, start, count, accumulator);
}

pub fn main(init: std.process.Init) !void {
    try ab.run(&names, measure, init, iterations);
}
