//! Each module's types beside the hand-written storage that does the same job, with the
//! builds in which the two must have the same size and alignment. The build compiles this
//! file as an object for every portable profile in every mode: a row that does not hold is a
//! compile error naming it. The object carries the rendered table, which the artifacts step
//! reads back out, so the layout of every profile is recorded without running on it.
const std = @import("std");
const builtin = @import("builtin");
const a = @import("aegis");
const DirectCondition = @import("DirectCondition.zig");

/// The builds a row's sizes must agree in: every build, every build but Debug (a Debug-only
/// diagnostic field), or ReleaseFast and ReleaseSmall (a check that follows Zig's runtime
/// safety, so ReleaseSafe keeps its field too).
pub const Equal = enum { every, release, unchecked };

pub const Row = struct {
    /// The catalogue module (ci/catalogue.zig).
    module: []const u8,
    /// The type as written.
    label: []const u8,
    aegis: type,
    /// The hand-written storage with the same job.
    direct: type,
    equal: Equal,
};

const Tag = struct {};
const Material = struct { key: [32]u8, nonce: u64, flags: u16 };
const States = enum { idle, open, closed };
const Link = a.state.Machine(States, enum { dial, close }, .{
    .initial = .idle,
    .terminal = &.{.closed},
    .edges = &.{ .{ .from = .idle, .on = .dial, .to = .open }, .{ .from = .open, .on = .close, .to = .closed } },
});
const Frame = struct {
    pub const aegis_public_frame = true;
    phase: u8,
    offset: u32,
};
fn cleanup(_: *u64) void {}
fn cleanupIo(_: *u64, _: std.Io) void {}
const Ranks = a.Order(&.{.{ .name = "root" }});
const Keys = a.handle.SlotPool(u64, Tag, .{ .generation = u64 });
const Slots = a.handle.SlotPool(u64, Tag, .{});
const CompactKeys = a.handle.SlotPool(u64, Tag, .{ .generation = u32, .compact = true });
const RowIndex = a.handle.Index(Tag, u32);
const Hashing = std.hash_map.AutoContext(u32);
const Least = struct {
    pub fn compare(_: Least, x: *const u64, y: *const u64) std.math.Order {
        return std.math.order(x.*, y.*);
    }
};
/// Whether the target locks memory; the type has no layout where it does not, as pages have no size there.
const locks = a.secret.LockedMemory.available;
/// A barrier's arrivals: 64 bits exchanged as one, under a lock where the target has no such atomics.
const DirectArrivals = if (@bitSizeOf(usize) >= 64) std.atomic.Value(u64) else struct { lock: std.atomic.Value(bool), value: u64 };
const FlatRecord = struct { id: u32, size: u64, name: []const u8 };
const PartsPair = struct { hash: []u32, window: []align(64) u8 };
const PartsCopy = struct { x: []u16 };
const DirectRegion = struct { memory: []u8, top: usize, reservation_len: usize };

pub const rows = [_]Row{
    .{ .module = "Secret", .label = "Secret([32]u8)", .aegis = a.Secret([32]u8), .direct = [32]u8, .equal = .every },
    .{ .module = "Secret", .label = "Secret(Material)", .aegis = a.Secret(Material), .direct = Material, .equal = .every },
    .{ .module = "SecretBytes", .label = "SecretBytes", .aegis = a.SecretBytes, .direct = struct { allocation: []u8, used_len: usize }, .equal = .every },
    .{ .module = "secret", .label = "secret.Choice", .aegis = a.secret.Choice, .direct = u1, .equal = .every },
    .{ .module = "secret", .label = "secret.OrderChoices", .aegis = a.secret.OrderChoices, .direct = struct { lt: u1, eq: u1, gt: u1 }, .equal = .every },
    .{ .module = "secret.Timing", .label = "secret.Timing", .aegis = a.secret.Timing, .direct = u64, .equal = .every },
    .{ .module = "secret.LockedMemory", .label = "secret.LockedMemory", .aegis = if (locks) a.secret.LockedMemory else void, .direct = if (locks) []u8 else void, .equal = .every },
    .{ .module = "Guarded", .label = "Guarded(u64)", .aegis = a.Guarded(u64), .direct = struct { lock: std.atomic.Value(bool), data: u64 }, .equal = .every },
    .{ .module = "Guarded", .label = "Guarded(u64).Guard", .aegis = a.Guarded(u64).Guard, .direct = *anyopaque, .equal = .every },
    .{ .module = "SpinRwGuarded", .label = "SpinRwGuarded(u64)", .aegis = a.SpinRwGuarded(u64), .direct = struct { state: std.atomic.Value(u32), data: u64 }, .equal = .every },
    .{ .module = "SpinRwGuarded", .label = "SpinRwGuarded(u64).ReadGuard", .aegis = a.SpinRwGuarded(u64).ReadGuard, .direct = *anyopaque, .equal = .every },
    .{ .module = "BlockingGuarded", .label = "BlockingGuarded(u64)", .aegis = a.BlockingGuarded(u64), .direct = struct { mutex: std.Io.Mutex, data: u64 }, .equal = .every },
    .{ .module = "BlockingGuarded", .label = "BlockingGuarded(u64).Guard", .aegis = a.BlockingGuarded(u64).Guard, .direct = *anyopaque, .equal = .every },
    .{ .module = "RwGuarded", .label = "RwGuarded(u64)", .aegis = a.RwGuarded(u64), .direct = struct { lock: std.Io.RwLock, admitted: std.atomic.Value(usize), limit: usize, data: u64 }, .equal = .every },
    .{ .module = "RwGuarded", .label = "RwGuarded(u64).ReadGuard", .aegis = a.RwGuarded(u64).ReadGuard, .direct = *anyopaque, .equal = .every },
    .{ .module = "Condition", .label = "Condition", .aegis = a.Condition, .direct = DirectCondition, .equal = .every },
    .{ .module = "Once", .label = "Once(u64)", .aegis = a.Once(u64), .direct = struct { state: std.atomic.Value(enum(u8) { empty, running, ready }), mutex: std.Io.Mutex, changed: DirectCondition, data: u64 }, .equal = .every },
    .{ .module = "Once", .label = "InitContext", .aegis = a.InitContext, .direct = void, .equal = .release },
    .{ .module = "Lazy", .label = "Lazy(u64)", .aegis = a.Lazy(u64), .direct = struct { state: std.atomic.Value(enum(u8) { empty, ready }), mutex: std.Io.Mutex, data: u64 }, .equal = .every },
    .{ .module = "Signal", .label = "Signal(u64)", .aegis = a.Signal(u64), .direct = struct { state: std.atomic.Value(enum(u32) { unset, setting, set }), value: u64 }, .equal = .every },
    .{ .module = "Pulse", .label = "Pulse", .aegis = a.Pulse, .direct = struct { generation: std.atomic.Value(u32) }, .equal = .every },
    .{ .module = "Barrier", .label = "Barrier", .aegis = a.Barrier, .direct = struct { arrivals: DirectArrivals, passed: std.atomic.Value(u32), parties: u32 }, .equal = .every },
    .{ .module = "io", .label = "io.ReadEnd", .aegis = a.io.ReadEnd, .direct = struct { interface: *anyopaque, context: *const anyopaque, failure: *const fn (*const anyopaque) ?anyerror }, .equal = .every },
    .{ .module = "io", .label = "io.WriteEnd", .aegis = a.io.WriteEnd, .direct = struct { interface: *anyopaque, context: *const anyopaque, failure: *const fn (*const anyopaque) ?anyerror }, .equal = .every },
    .{ .module = "points", .label = "points.Point", .aegis = a.points.Point, .direct = struct { set: []const u8, name: []const u8 }, .equal = .every },
    .{ .module = "points", .label = "points.Driver", .aegis = a.points.Driver, .direct = struct { context: *anyopaque, vtable: *const anyopaque }, .equal = .every },
    .{ .module = "Atomic", .label = "Atomic(units.Bytes(u64))", .aegis = a.Atomic(a.units.Bytes(u64)), .direct = std.atomic.Value(u64), .equal = .every },
    .{ .module = "Atomic", .label = "Atomic(?*u64)", .aegis = a.Atomic(?*u64), .direct = std.atomic.Value(?*u64), .equal = .every },
    .{ .module = "Shared", .label = "Shared(u64, cleanup)", .aegis = a.Shared(u64, cleanup), .direct = *anyopaque, .equal = .release },
    .{ .module = "Shared", .label = "SharedIo(u64, cleanup)", .aegis = a.SharedIo(u64, cleanupIo), .direct = *anyopaque, .equal = .release },
    .{ .module = "Shared", .label = "SharedWeak(u64, cleanup)", .aegis = a.SharedWeak(u64, cleanup), .direct = *anyopaque, .equal = .release },
    .{ .module = "Shared", .label = "SharedWeak(u64, cleanup).Weak", .aegis = a.SharedWeak(u64, cleanup).Weak, .direct = *anyopaque, .equal = .release },
    .{ .module = "Shared", .label = "SharedWeakIo(u64, cleanup)", .aegis = a.SharedWeakIo(u64, cleanupIo), .direct = *anyopaque, .equal = .release },
    .{ .module = "Order", .label = "Order(ranks).Context", .aegis = Ranks.Context, .direct = void, .equal = .release },
    .{ .module = "Order", .label = "Order(ranks).Ordered(BlockingGuarded(u64), 0)", .aegis = Ranks.Ordered(a.BlockingGuarded(u64), 0), .direct = a.BlockingGuarded(u64), .equal = .every },
    .{ .module = "Confined", .label = "Confined(u64)", .aegis = a.Confined(u64), .direct = u64, .equal = .unchecked },
    .{ .module = "int", .label = "int.Checked(u32)", .aegis = a.int.Checked(u32), .direct = u32, .equal = .every },
    .{ .module = "int", .label = "int.Saturating(i64)", .aegis = a.int.Saturating(i64), .direct = i64, .equal = .every },
    .{ .module = "int", .label = "int.Ranged(u8, 1, 9)", .aegis = a.int.Ranged(u8, 1, 9), .direct = u8, .equal = .every },
    .{ .module = "id", .label = "id.Id(Tag, u64)", .aegis = a.id.Id(Tag, u64), .direct = u64, .equal = .every },
    .{ .module = "id", .label = "id.NonZero(Tag, u32)", .aegis = a.id.NonZero(Tag, u32), .direct = u32, .equal = .every },
    .{ .module = "id", .label = "id.Counter(Tag, u64)", .aegis = a.id.Counter(Tag, u64), .direct = u64, .equal = .every },
    .{ .module = "units", .label = "units.Count(Tag, u32)", .aegis = a.units.Count(Tag, u32), .direct = u32, .equal = .every },
    .{ .module = "units", .label = "units.Bytes(usize)", .aegis = a.units.Bytes(usize), .direct = usize, .equal = .every },
    .{ .module = "units", .label = "units.Duration(.millisecond, i64)", .aegis = a.units.Duration(.millisecond, i64), .direct = i64, .equal = .every },
    .{ .module = "units", .label = "units.Instant(.awake, .nanosecond, i96)", .aegis = a.units.Instant(.awake, .nanosecond, i96), .direct = i96, .equal = .every },
    .{ .module = "bounded", .label = "bounded.Array(u64, 4)", .aegis = a.bounded.Array(u64, 4), .direct = struct { storage: [4]u64, used: usize }, .equal = .every },
    .{ .module = "bounded", .label = "bounded.Ring(u64, 4)", .aegis = a.bounded.Ring(u64, 4), .direct = struct { storage: [4]u64, head: usize, used: usize }, .equal = .every },
    .{ .module = "bounded", .label = "bounded.Buffer(u64)", .aegis = a.bounded.Buffer(u64), .direct = struct { storage: []u64, gpa: ?std.mem.Allocator, maximum: usize, used: usize }, .equal = .every },
    .{ .module = "bounded", .label = "bounded.List(u64)", .aegis = a.bounded.List(u64), .direct = struct { storage: []u64, gpa: ?std.mem.Allocator, maximum: usize, used: usize }, .equal = .every },
    .{ .module = "bounded", .label = "bounded.Limit(u32)", .aegis = a.bounded.Limit(u32), .direct = u32, .equal = .every },
    .{ .module = "bounded", .label = "bounded.Budget(u32)", .aegis = a.bounded.Budget(u32), .direct = struct { ceiling: u32, taken: u32 }, .equal = .release },
    .{ .module = "bounded", .label = "bounded.Budget(u32).Reservation", .aegis = a.bounded.Budget(u32).Reservation, .direct = struct { budget: *anyopaque, amount: u32 }, .equal = .release },
    .{ .module = "bounded", .label = "bounded.Map(u32, u64, 4, Context)", .aegis = a.bounded.Map(u32, u64, 4, Hashing), .direct = struct { table: [8]u3, keys: [4]u32, values: [4]u64, used: usize }, .equal = .every },
    .{ .module = "bounded", .label = "bounded.Set(u32, 4, Context)", .aegis = a.bounded.Set(u32, 4, Hashing), .direct = struct { table: [8]u3, keys: [4]u32, used: usize }, .equal = .every },
    .{ .module = "bounded", .label = "bounded.PriorityQueue(u64, 4, Context)", .aegis = a.bounded.PriorityQueue(u64, 4, Least), .direct = struct { storage: [4]u64, used: usize }, .equal = .every },
    .{ .module = "own", .label = "own.Owned(u64, cleanup)", .aegis = a.own.Owned(u64, cleanup), .direct = u64, .equal = .unchecked },
    .{ .module = "own", .label = "own.OwnedIo(u64, cleanup)", .aegis = a.own.OwnedIo(u64, cleanupIo), .direct = u64, .equal = .unchecked },
    .{ .module = "own", .label = "own.Unowned(Io.File)", .aegis = a.own.Unowned(std.Io.File), .direct = std.Io.File, .equal = .every },
    .{ .module = "state", .label = "state.Machine(...).At(.idle, u64)", .aegis = Link.At(.idle, u64), .direct = u64, .equal = .release },
    .{ .module = "state", .label = "state.Machine(...).Runtime(u64)", .aegis = Link.Runtime(u64), .direct = struct { payload: u64, state: States }, .equal = .every },
    .{ .module = "scope", .label = "scope.Ref(Brand, *u64)", .aegis = a.scope.Ref(Tag, *u64), .direct = *u64, .equal = .unchecked },
    .{ .module = "scope", .label = "scope.Ref(Brand, []u8)", .aegis = a.scope.Ref(Tag, []u8), .direct = []u8, .equal = .unchecked },
    .{ .module = "scope", .label = "scope.Table(Brand)", .aegis = a.scope.Table(Tag), .direct = void, .equal = .unchecked },
    .{ .module = "Region", .label = "Region", .aegis = a.Region, .direct = DirectRegion, .equal = .unchecked },
    .{ .module = "Region", .label = "Region.Mark", .aegis = a.Region.Mark, .direct = usize, .equal = .unchecked },
    .{ .module = "Region", .label = "Region.Tail(u64)", .aegis = a.Region.Tail(u64), .direct = struct { region: *anyopaque, start: usize }, .equal = .unchecked },
    .{ .module = "handle", .label = "handle.SlotPool(u64, Tag, .{})", .aegis = Slots, .direct = struct { region: DirectRegion, slots: []u64, free_head: u32, used: u32 }, .equal = .unchecked },
    .{ .module = "flat", .label = "flat.Flat(FlatRecord).View", .aegis = a.flat.Flat(FlatRecord).View, .direct = [*]const u8, .equal = .every },
    .{ .module = "flat", .label = "flat.Flat(FlatRecord).Builder", .aegis = a.flat.Flat(FlatRecord).Builder, .direct = struct { image: *anyopaque, at: usize, depth: usize, done: u64 }, .equal = .every },
    .{ .module = "flat", .label = "flat.Image", .aegis = a.flat.Image, .direct = struct { tail: *anyopaque, start: usize, open: usize, depth: usize }, .equal = .every },
    .{ .module = "parts", .label = "parts.Block(PartsPair)", .aegis = a.parts.Block(PartsPair), .direct = struct { memory: []align(64) u8, counts: struct { hash: usize, window: usize } }, .equal = .every },
    .{ .module = "parts", .label = "parts.Block(PartsPair).Plan", .aegis = a.parts.Block(PartsPair).Plan, .direct = struct { counts: struct { hash: usize, window: usize }, end: usize }, .equal = .every },
    .{ .module = "parts", .label = "parts.Repeat(PartsCopy)", .aegis = a.parts.Repeat(PartsCopy), .direct = struct { memory: []u8, stride: usize, count: usize, each: struct { x: usize } }, .equal = .every },
    .{ .module = "handle", .label = "handle.SlotPool(u64, Tag, .{}).Slot", .aegis = Slots.Slot, .direct = struct { value: u64, next: u32 }, .equal = .unchecked },
    .{ .module = "handle", .label = "handle.SlotPool(u64, Tag, .{}).Handle", .aegis = Slots.Handle, .direct = u32, .equal = .every },
    .{ .module = "handle", .label = "handle.RunPool(u64, Tag).Run", .aegis = a.handle.RunPool(u64, Tag).Run, .direct = struct { start: u32, len: u32 }, .equal = .every },
    .{ .module = "handle", .label = "handle.OptionalIndex(Tag, u32)", .aegis = a.handle.OptionalIndex(Tag, u32), .direct = u32, .equal = .every },
    .{ .module = "handle", .label = "handle.Offset(Tag, u32)", .aegis = a.handle.Offset(Tag, u32), .direct = u32, .equal = .every },
    .{ .module = "handle", .label = "handle.SlotPool(u64, Tag, .{ .generation = u64 }).Key", .aegis = Keys.Key, .direct = struct { instance: struct { namespace: u128, serial: u64 }, index: usize, generation: u64 }, .equal = .every },
    .{ .module = "handle", .label = "handle.Index(Tag, u32)", .aegis = a.handle.Index(Tag, u32), .direct = u32, .equal = .every },
    .{ .module = "handle", .label = "handle.SlotPool(u64, Tag, .{ .generation = u32, .compact = true }).Key", .aegis = CompactKeys.Key, .direct = u64, .equal = .every },
    .{ .module = "handle", .label = "handle.SlotPool(u64, Tag, .{ .generation = u32, .compact = true }).OptionalHandle", .aegis = CompactKeys.OptionalHandle, .direct = u64, .equal = .every },
    .{ .module = "handle", .label = "handle.IndexList(u64, Index(Tag, u32))", .aegis = a.handle.IndexList(u64, RowIndex), .direct = struct { region: DirectRegion, items: []u64 }, .equal = .unchecked },
    .{ .module = "handle", .label = "handle.IndexSet(Index(Tag, u32))", .aegis = a.handle.IndexSet(RowIndex), .direct = struct { region: DirectRegion, words: []usize, used: usize }, .equal = .unchecked },
    .{ .module = "input", .label = "input.NonEmpty(u8)", .aegis = a.input.NonEmpty(u8), .direct = []const u8, .equal = .every },
    .{ .module = "input", .label = "input.Finite(f64)", .aegis = a.input.Finite(f64), .direct = f64, .equal = .every },
    .{ .module = "input", .label = "input.Untrusted([]const u8)", .aegis = a.input.Untrusted([]const u8), .direct = []const u8, .equal = .every },
    .{ .module = "input", .label = "input.Untrusted(u32)", .aegis = a.input.Untrusted(u32), .direct = u32, .equal = .every },
    .{ .module = "err", .label = "err.Context(Frame, 4)", .aegis = a.err.Context(Frame, 4), .direct = struct { buffer: [4]Frame, len: usize, truncated: bool }, .equal = .every },
    .{ .module = "err", .label = "err.PublicText(16)", .aegis = a.err.PublicText(16), .direct = struct { bytes: [16]u8, len: usize, truncated: bool }, .equal = .every },
};

/// A row's module and label, for code that runs: the rows themselves hold types.
pub const Name = struct { module: []const u8, label: []const u8 };
pub const names: [rows.len]Name = blk: {
    var out: [rows.len]Name = undefined;
    for (&out, rows) |*name, row| name.* = .{ .module = row.module, .label = row.label };
    break :blk out;
};

fn required(equal: Equal) bool {
    return switch (equal) {
        .every => true,
        .release => builtin.optimize != .debug,
        .unchecked => builtin.optimize == .fast or builtin.optimize == .small,
    };
}

comptime {
    @setEvalBranchQuota(100_000);
    for (rows) |row| {
        if (required(row.equal) and (@sizeOf(row.aegis) != @sizeOf(row.direct) or @alignOf(row.aegis) != @alignOf(row.direct)))
            @compileError(std.fmt.comptimePrint("{s} {s}: {d} bytes aligned {d}, hand-written {d} aligned {d}", .{ row.module, row.label, @sizeOf(row.aegis), @alignOf(row.aegis), @sizeOf(row.direct), @alignOf(row.direct) }));
    }
}

/// What the artifacts step looks for in the object: the table starts after it.
pub const begin_marker = "aegis layout report\n";
pub const end_marker = "\nend of aegis layout report\n";

const report = blk: {
    @setEvalBranchQuota(1_000_000);
    var text: []const u8 = begin_marker ++ std.fmt.comptimePrint("# Layouts: {s}-{s}-{s}, {t}\n\n", .{ @tagName(builtin.target.cpu.arch), @tagName(builtin.target.os.tag), @tagName(builtin.target.abi), builtin.optimize });
    text = text ++ "Bytes and alignment of each type and of the hand-written storage with its job. `equal` names the builds in which they must match; this build holds every row it names.\n\n| Module | Type | aegis | Hand-written | Equal in |\n|---|---|---|---|---|\n";
    for (rows) |row| text = text ++ std.fmt.comptimePrint("| {s} | `{s}` | {d}/{d} | {d}/{d} | {s} |\n", .{ row.module, row.label, @sizeOf(row.aegis), @alignOf(row.aegis), @sizeOf(row.direct), @alignOf(row.direct), switch (row.equal) {
        .every => "every build",
        .release => "ReleaseSafe, ReleaseFast, ReleaseSmall",
        .unchecked => "ReleaseFast, ReleaseSmall",
    } });
    break :blk text ++ end_marker;
};

export const aegis_layout_report: [report.len]u8 = report[0..report.len].*;
