//! Negative compilation must fail for the intended shape-validation reason.
//! Each case is a whole program, written to the cache and compiled there: it
//! must never compile, so it is no source of the package.
const std = @import("std");
const side_by_side = @import("side_by_side.zig");

const Case = struct { name: []const u8, source: []const u8, message: []const u8 };

const cases = [_]Case{
    .{ .name = "slice", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret([]u8);
    \\}
    },
    .{ .name = "pointer", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret(*u8);
    \\}
    },
    .{ .name = "aggregate", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret(struct { bytes: [32]u8, pointer: *const u8 });
    \\}
    },
    .{ .name = "optional", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret(?*u8);
    \\}
    },
    .{ .name = "union", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret(union(enum) { bytes: [32]u8, pointer: *u8 });
    \\}
    },
    .{ .name = "function", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret(*const fn () void);
    \\}
    },
    .{ .name = "nested", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret([2]struct { value: ?[]const u8 });
    \\}
    },
    .{ .name = "resource", .message = "Secret requires", .source =
    \\const aegis = @import("aegis");
    \\comptime {
    \\    _ = aegis.Secret(struct {
    \\        const Self = @This();
    \\        value: u64,
    \\        pub fn deinit(_: *Self) void {}
    \\    });
    \\}
    },
    .{ .name = "format", .message = "SecretNotFormattable", .source =
    \\const std = @import("std");
    \\const aegis = @import("aegis");
    \\export fn format() void {
    \\    var secret = aegis.Secret([32]u8).init(@splat(0));
    \\    defer secret.deinit();
    \\    var buffer: [128]u8 = undefined;
    \\    var writer = std.Io.Writer.fixed(&buffer);
    \\    writer.print("{f}", .{&secret}) catch return;
    \\}
    },
    .{ .name = "bytes_format", .message = "SecretNotFormattable", .source =
    \\const std = @import("std");
    \\const aegis = @import("aegis");
    \\export fn denied(gpa: *const std.mem.Allocator) void {
    \\    var secret = aegis.SecretBytes.init(gpa.*, 32) catch @panic("allocation failure");
    \\    defer secret.deinit(gpa.*);
    \\    var output: [128]u8 = undefined;
    \\    var writer = std.Io.Writer.fixed(&output);
    \\    writer.print("{f}", .{secret}) catch return;
    \\}
    },
    .{ .name = "order_cycle", .message = "cyclic lock order", .source =
    \\const a = @import("aegis");
    \\const O = a.Order(&.{ .{ .name = "one", .after = &.{1} }, .{ .name = "two", .after = &.{0} } });
    \\export fn bad() usize {
    \\    return @sizeOf(O.Context);
    \\}
    },
    .{ .name = "zero_ring", .message = "ring capacity must be nonzero", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.bounded.Ring(u64, 0));
    \\}
    },
    .{ .name = "append_by_value_refuses_moveInto", .message = "declares moveInto: use appendFrom", .source =
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad(list: *a.bounded.Array(Charge, 2), charge: *Charge) void {
    \\    list.append(charge.*) catch return;
    \\}
    },
    .{ .name = "pop_by_value_refuses_moveInto", .message = "declares moveInto: use popInto", .source =
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad(list: *a.bounded.Buffer(Charge)) void {
    \\    _ = list.pop();
    \\}
    },
    .{ .name = "append_slice_refuses_moveInto", .message = "declares moveInto: use appendFrom for each", .source =
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad(list: *a.bounded.Buffer(Charge), charge: *Charge) void {
    \\    list.appendSlice(charge[0..1]) catch return;
    \\}
    },
    .{ .name = "print_refuses_other_than_bytes", .message = "print writes bytes, and this holds u16", .source =
    \\const a = @import("aegis");
    \\export fn bad(list: *a.bounded.Buffer(u16)) void {
    \\    list.print("text", .{}) catch return;
    \\}
    },
    .{ .name = "push_by_value_refuses_moveInto", .message = "declares moveInto: use pushFrom", .source =
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad(ring: *a.bounded.Ring(Charge, 2), charge: *Charge) void {
    \\    ring.push(charge.*) catch return;
    \\}
    },
    .{ .name = "overwrite_by_value_refuses_moveInto", .message = "declares moveInto: use overwriteFrom", .source =
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad(ring: *a.bounded.RingBuffer(Charge), charge: *Charge) void {
    \\    _ = ring.overwrite(charge.*);
    \\}
    },
    .{ .name = "flat_target_width", .message = "Flat lays out integers of a stated width and sign", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.flat.Flat(struct { seconds: c_long }).View);
    \\}
    },
    .{ .name = "flat_target_width_tag", .message = "Flat lays out integers of a stated width and sign", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.flat.Flat(struct { shape: union(enum(c_long)) { none, circle: f32 } }).View);
    \\}
    },
    .{ .name = "id_domain", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\const A = a.id.Id(struct {}, u64);
    \\const B = a.id.Id(struct {}, u64);
    \\export fn bad() bool {
    \\    return A.fromRaw(1).eql(B.fromRaw(1));
    \\}
    },
    .{ .name = "count_domain", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\const A = a.units.Count(struct {}, u64);
    \\const B = a.units.Count(struct {}, u64);
    \\export fn bad() void {
    \\    _ = A.fromRaw(1).add(B.fromRaw(1));
    \\}
    },
    .{ .name = "byte_unit", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.units.Bytes(u64).fromRaw(1).add(a.units.Bits(u64).fromRaw(1));
    \\}
    },
    .{ .name = "clock_domain", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\const A = a.units.Instant(.awake, .second, i64);
    \\const B = a.units.Instant(.real, .second, i64);
    \\export fn bad() void {
    \\    _ = A.fromRaw(1).durationTo(B.fromRaw(1));
    \\}
    },
    .{ .name = "duration_unit", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.units.Duration(.second, u64).fromRaw(1).add(a.units.Duration(.millisecond, u64).fromRaw(1));
    \\}
    },
    .{ .name = "instant_add", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\const A = a.units.Instant(.awake, .second, i64);
    \\export fn bad() void {
    \\    _ = A.fromRaw(1).add(A.fromRaw(2));
    \\}
    },
    .{ .name = "integer_policy", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\fn take(_: a.int.Checked(u64)) void {}
    \\export fn bad() void {
    \\    take(a.int.Saturating(u64).init(1));
    \\}
    },
    .{ .name = "range_bounds", .message = "min <= max", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.int.Ranged(u8, 3, 1));
    \\}
    },
    .{ .name = "float_cast", .message = "integer source", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.int.cast(u64, @as(f32, 1));
    \\}
    },
    .{ .name = "zero_width", .message = "nonzero-width", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.int.Checked(u0));
    \\}
    },
    .{ .name = "signed_counter", .message = "unsigned representation", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.id.Counter(struct {}, i64));
    \\}
    },
    .{ .name = "partial_encoding", .message = "whole-byte", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.int.Checked(u7).init(1).toBytes(.big);
    \\}
    },
    .{ .name = "id_repr", .message = "ABI scalar requires", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.id.Id(struct {}, u3));
    \\}
    },
    .{ .name = "unit_repr", .message = "ABI scalar requires", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.units.Count(struct {}, i96));
    \\}
    },
    .{ .name = "range_repr", .message = "ABI scalar requires", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.int.Ranged(u24, 0, 1));
    \\}
    },
    .{ .name = "clock_width", .message = "whole-byte integer representation", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.units.Duration(.second, i12));
    \\}
    },
    .{ .name = "id_step", .message = "expected type", .source =
    \\const a = @import("aegis");
    \\const Seq = a.id.Id(struct {}, u64);
    \\export fn bad(seq: Seq) u64 {
    \\    const moved = seq.advance(a.units.Bytes(u64).fromRaw(1)) catch return 0;
    \\    return moved.raw();
    \\}
    },
    .{ .name = "id_signed_step", .message = "unsigned representation", .source =
    \\const a = @import("aegis");
    \\export fn bad() i32 {
    \\    const next = a.id.Id(struct {}, i32).fromRaw(1).successor() catch return 0;
    \\    return next.raw();
    \\}
    },
    .{ .name = "id_step_type", .message = "Step must be a units.Count", .source =
    \\const a = @import("aegis");
    \\const Tag = struct {
    \\    pub const Step = u32;
    \\};
    \\export fn bad() usize {
    \\    return @sizeOf(a.id.Id(Tag, u64).Step);
    \\}
    },
    .{ .name = "atomic_type", .message = "enum with an integer backing", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.Atomic(u32));
    \\}
    },
    .{ .name = "atomic_arith", .message = "add and sub take its own type", .source =
    \\const a = @import("aegis");
    \\export fn bad() u32 {
    \\    var cell: a.Atomic(a.id.Id(struct {}, u32)) = .init(.fromRaw(1));
    \\    return (cell.fetchAdd(.fromRaw(1), .monotonic) catch return 0).raw();
    \\}
    },
    .{ .name = "atomic_width", .message = "8, 16, 32 or 64-bit backing", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.Atomic(a.units.Duration(.nanosecond, i96)));
    \\}
    },
    .{ .name = "atomic_pointer_order", .message = "an address has no order here", .source =
    \\const a = @import("aegis");
    \\var target: u32 = 0;
    \\export fn bad() void {
    \\    var cell: a.Atomic(*u32) = .init(&target);
    \\    _ = cell.fetchMax(&target, .monotonic);
    \\}
    },
    .{ .name = "atomic_pointer_arith", .message = "add and sub take its own type", .source =
    \\const a = @import("aegis");
    \\var target: u32 = 0;
    \\export fn bad() void {
    \\    var cell: a.Atomic(*u32) = .init(&target);
    \\    _ = cell.fetchAddWrapping(&target, .monotonic);
    \\}
    },
    .{ .name = "atomic_futex_width", .message = "a futex waits on a 32-bit word", .source =
    \\const std = @import("std");
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    var cell: a.Atomic(a.id.Id(struct {}, u64)) = .init(.fromRaw(1));
    \\    cell.wake(std.Io.Threaded.global_single_threaded.io(), 1);
    \\}
    },
    .{ .name = "atomic_futex_provider", .message = "has no futexWake", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    var cell: a.Atomic(a.id.Id(struct {}, u32)) = .init(.fromRaw(1));
    \\    var nothing: struct { x: u8 = 0 } = .{};
    \\    cell.wake(&nothing, 1);
    \\}
    },
    .{ .name = "duration_seconds_float", .message = "toSeconds takes a float type, not u32", .source =
    \\const a = @import("aegis");
    \\export fn bad() u32 {
    \\    return a.units.Duration(.millisecond, i64).fromRaw(1).toSeconds(u32);
    \\}
    },
    .{ .name = "duration_timespec_shape", .message = "a timespec is a struct of integer sec and nsec", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.units.Duration(.millisecond, i64).fromRaw(1).toTimespec(struct { seconds: i64, nsec: i64 });
    \\}
    },
    .{ .name = "duration_timespec_nsec", .message = "a timespec's nsec holds 999_999_999", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.units.Duration(.millisecond, i64).fromRaw(1).toTimespec(struct { sec: i64, nsec: i16 }) catch {};
    \\}
    },
    .{ .name = "duration_clamped_exact", .message = "a clamped conversion to a coarser unit rounds", .source =
    \\const std = @import("std");
    \\const a = @import("aegis");
    \\export fn bad(nanoseconds: i64) i64 {
    \\    return a.units.Duration(.millisecond, i64).fromIoDurationClamped(std.Io.Duration.fromNanoseconds(nanoseconds), .exact).raw();
    \\}
    },
    .{ .name = "atomic_slice", .message = "single-item pointer", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.Atomic([]u8));
    \\}
    },
    .{ .name = "state_no_edge", .message = "state: no edge from .closed on .dial", .source =
    \\const state = @import("aegis").state;
    \\const S = enum { idle, closed };
    \\const E = enum { dial, close };
    \\const edges = [_]state.Edge(S, E){.{ .from = .idle, .on = .close, .to = .closed }};
    \\const M = state.Machine(S, E, .{ .initial = .idle, .terminal = &.{.closed}, .edges = &edges });
    \\export fn bad(phase: *S) void {
    \\    phase.* = M.after(.closed, .dial);
    \\}
    },
    .{ .name = "parts_overlap_bool", .message = "an overlap alternative holds only items every bit pattern of which is a value", .source =
    \\const parts = @import("aegis").parts;
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; counts: []u32, flags: []bool };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "parts_overlap_pointer", .message = "an overlap alternative holds only items every bit pattern of which is a value", .source =
    \\const parts = @import("aegis").parts;
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; words: []usize, links: ?struct { next: []*u8 } };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "parts_overlap_enum", .message = "an overlap alternative holds only items every bit pattern of which is a value", .source =
    \\const parts = @import("aegis").parts;
    \\const Kind = enum(u8) { a, b };
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; bytes: []u8, kinds: []extern struct { kind: Kind, n: u8 } };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "parts_overlap_partial_int", .message = "u21 in []u21 does not fill its bytes", .source =
    \\const parts = @import("aegis").parts;
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; bytes: []u8, points: []u21 };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "parts_overlap_partial_packed", .message = "does not fill its bytes", .source =
    \\const parts = @import("aegis").parts;
    \\const Color = packed struct(u24) { r: u8, g: u8, b: u8 };
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; words: []u32, colors: []Color };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "parts_overlap_sentinel", .message = "ends in a value its type fixes", .source =
    \\const parts = @import("aegis").parts;
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; words: []u32, names: [][7:0]u8 };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "parts_overlap_auto_struct", .message = "is an auto-layout struct", .source =
    \\const parts = @import("aegis").parts;
    \\const Shared = struct { pub const arrangement: parts.Arrangement = .overlap; bytes: []u8, pairs: []struct { a: u32, b: u16 } };
    \\comptime {
    \\    _ = parts.Block(struct { shared: Shared });
    \\}
    },
    .{ .name = "range_convert_apart", .message = "share no value", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.int.Ranged(u8, 1, 2).literal(1).convert(a.int.Ranged(u8, 5, 6));
    \\}
    },
    .{ .name = "range_clamp_float", .message = "clamp takes an integer, not comptime_float", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.int.Ranged(u8, 1, 9).clamp(1.5);
    \\}
    },
    .{ .name = "barrier_of_none", .message = "0 is outside the range 1 to 16777216", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.Barrier.init(.literal(0));
    \\}
    },
    .{ .name = "compact_generation_missing", .message = "a compact key has a generation", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.handle.SlotPool(u64, struct {}, .{ .compact = true }));
    \\}
    },
    .{ .name = "compact_generation_width", .message = "its generation leaves room for a position", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.handle.SlotPool(u64, struct {}, .{ .generation = u64, .compact = true }).Key);
    \\}
    },
    .{ .name = "index_list_position", .message = "IndexList is indexed by a handle.Index, not by u32", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.handle.IndexList(u64, u32));
    \\}
    },
    .{ .name = "insert_by_value_refuses_moveInto", .message = "declares moveInto: use insertFrom", .source =
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad(list: *a.bounded.Array(Charge, 2), charge: *Charge) void {
    \\    list.insert(0, charge.*) catch return;
    \\}
    },
    .{ .name = "zero_map", .message = "map capacity must be nonzero", .source =
    \\const std = @import("std");
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.bounded.Map(u8, u8, 0, std.hash_map.AutoContext(u8)));
    \\}
    },
    .{ .name = "map_key_moves", .message = "bounded: a key is copied", .source =
    \\const std = @import("std");
    \\const a = @import("aegis");
    \\const Charge = a.bounded.Budget(u32).Reservation;
    \\export fn bad() usize {
    \\    return @sizeOf(a.bounded.Map(Charge, u8, 4, std.hash_map.AutoContext(u8)));
    \\}
    },
    .{ .name = "map_context_state", .message = "made by initContext(context)", .source =
    \\const a = @import("aegis");
    \\const Seeded = struct {
    \\    seed: u64,
    \\    pub fn hash(self: Seeded, key: u8) u64 {
    \\        return self.seed ^ key;
    \\    }
    \\    pub fn eql(_: Seeded, x: u8, y: u8) bool {
    \\        return x == y;
    \\    }
    \\};
    \\export fn bad() usize {
    \\    const map: a.bounded.Map(u8, u8, 4, Seeded) = .init;
    \\    return map.len();
    \\}
    },
    .{ .name = "refined_mutable", .message = "hold a pointer to const", .source =
    \\const a = @import("aegis");
    \\fn holds(_: []u8) bool {
    \\    return true;
    \\}
    \\export fn bad() usize {
    \\    return @sizeOf(a.input.Refined([]u8, holds));
    \\}
    },
    .{ .name = "refined_error_union", .message = "hold a pointer to const", .source =
    \\const a = @import("aegis");
    \\const Read = error{Bad}![]u8;
    \\fn holds(_: Read) bool {
    \\    return true;
    \\}
    \\export fn bad() usize {
    \\    return @sizeOf(a.input.Refined(Read, holds));
    \\}
    },
    .{ .name = "refined_literal", .message = "the literal is refused by the predicate of", .source =
    \\const a = @import("aegis");
    \\export fn bad() void {
    \\    _ = a.input.NonEmpty(u8).literal("");
    \\}
    },
    .{ .name = "finite_integer", .message = "Finite takes a float type, not u8", .source =
    \\const a = @import("aegis");
    \\export fn bad() usize {
    \\    return @sizeOf(a.input.Finite(u8));
    \\}
    },
};

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) return error.ZigExecutableRequired;
    const dir = std.Io.Dir.cwd();
    try dir.createDirPath(init.io, ".zig-cache/negative/cases");
    // Every case compiles side by side; each is then checked in the order below.
    var argvs: [cases.len][]const []const u8 = undefined;
    for (cases, &argvs) |case, *argv| {
        const path = try a.print(".zig-cache/negative/cases/{s}.zig", .{case.name});
        try dir.writeFile(init.io, .{ .sub_path = path, .data = try a.print("{s}\n", .{case.source}) });
        argv.* = try a.dupe([]const u8, &.{ args[1], "build-obj", "--dep", "aegis", try a.print("-Mroot={s}", .{path}), "-Maegis=src/root.zig", "-fno-emit-bin", "--cache-dir", ".zig-cache/negative", "--global-cache-dir", ".zig-cache/global" });
    }
    var results: [cases.len]side_by_side.Result = undefined;
    try side_by_side.runAll(init.io, init.gpa, init.environ_map, &argvs, .{ .stdout = .limited(4096), .stderr = .limited(16384) }, &results);
    for (cases, results) |case, outcome| {
        const result = try outcome;
        defer init.gpa.free(result.stdout);
        defer init.gpa.free(result.stderr);
        if (result.term != .exited or result.term.exited == 0 or std.mem.find(u8, result.stderr, case.message) == null) {
            var out = std.Io.File.stderr().writerStreaming(init.io, &.{});
            try out.interface.print("negative {s}: expected {s}\n{s}", .{ case.name, case.message, result.stderr });
            try out.interface.flush();
            return error.NegativeCaseNotDiagnosed;
        }
    }
}
