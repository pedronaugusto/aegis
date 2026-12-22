const std = @import("std");
const aegis = @import("aegis");
pub fn main() !void {
    var owned_secret = aegis.Secret([32]u8).init(@splat(0));
    defer owned_secret.deinit();
    var allocated = try aegis.SecretBytes.init(std.heap.page_allocator, 64);
    defer allocated.deinit(std.heap.page_allocator);
    try allocated.replace("consumer fixture");
    try allocated.reserve(std.heap.page_allocator, 96);
    var shared = aegis.Guarded(u64).init(0);
    var held = shared.acquire();
    defer held.deinit();
    held.value().* += owned_secret.expose()[0];
    const n = try aegis.int.Checked(usize).init(7).mul(9);
    const identifier = aegis.id.Id(struct {}, u64).fromRaw(n.raw());
    const bytes = try aegis.units.Bits(u64).fromRaw(identifier.raw()).toBytesRounded(.up);
    aegis.assert.invariant(bytes.eql(.fromRaw(8)), "checked byte conversion");
    const wait = aegis.units.clampTimeout(.{ .duration = .{ .raw = .max, .clock = .awake } });
    const Seconds = aegis.units.Duration(.second, u32);
    aegis.assert.invariant(Seconds.fromIoDurationClamped(wait.duration.raw, .down).eql(.fromRaw(std.math.maxInt(u32))), "a span past the type is its longest");
    var queue: aegis.bounded.Ring(u32, 2) = .init;
    try queue.push(1);
    try queue.push(2);
    aegis.assert.invariant(queue.overwrite(3).? == 1 and queue.pop().? == 2, "values go in and out of a ring by copy");
    var budget = aegis.bounded.Budget(u32).init(8);
    var charge = try budget.reserve(8);
    var charges: aegis.bounded.Array(aegis.bounded.Budget(u32).Reservation, 1) = .init;
    try charges.appendFrom(&charge);
    try charges.popInto(&charge);
    charge.release();
    var first = try aegis.Shared(u32, ignore).create(std.heap.page_allocator, 7);
    var second = first.retain();
    var last: u32 = 0;
    aegis.assert.invariant(!first.releaseInto(&last) and second.releaseInto(&last) and last == 7, "the last holder has the payload");
    var domain = aegis.handle.Domain.init(0x1234);
    const Pool = aegis.handle.SlotPool(u32, struct {}, .{ .generation = u64 });
    var slots: [@sizeOf(Pool.Slot)]u8 align(@alignOf(Pool.Slot)) = undefined;
    var pool = try Pool.init(.fixed(&slots), try domain.issue());
    defer pool.deinit(ignore);
    var item: u32 = 5;
    const key = try pool.insert(&item);
    try pool.remove(key, &item);
    const parsed = try aegis.input.Untrusted([]const u8).init(&.{5}).parse({}, parse);
    var diagnostics: aegis.err.Context(Frame, 1) = .{};
    diagnostics.push(.{ .offset = parsed.value });
    var buffer: [32]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try diagnostics.format(&writer);
}

fn ignore(_: *u32) void {}
const Parsed = struct { value: u8 };
fn parse(_: void, bytes: []const u8) error{Truncated}!Parsed {
    if (bytes.len != 1) return error.Truncated;
    return .{ .value = bytes[0] };
}
const Frame = struct {
    pub const aegis_public_frame = true;
    offset: u8,
};

// Every namespace is reachable from the one module a consumer imports.
comptime {
    _ = .{
        aegis.secret.Choice,   aegis.Guarded,         aegis.Condition,   aegis.Once,
        aegis.int.Checked,     aegis.id.Id,           aegis.units.Bytes, aegis.assert.invariant,
        aegis.handle.SlotPool, aegis.input.Untrusted, aegis.err.Context, aegis.bounded.Array,
        aegis.own.Owned,       aegis.state.Machine,   aegis.scope.Table, aegis.scope.Ref,
        aegis.Region,
    };
}
