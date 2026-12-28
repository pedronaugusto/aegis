const std = @import("std");
const shake = @import("shakedown");
const input = @import("root.zig").input;
const t = std.testing;
const Header = struct { body: []const u8, kind: u8 };
const ParseError = error{ Truncated, LimitExceeded, Canceled };
fn parse(limit: usize, bytes: []const u8) ParseError!Header {
    if (bytes.len < 2) return error.Truncated;
    if (bytes[1] > limit) return error.LimitExceeded;
    if (bytes.len - 2 < bytes[1]) return error.Truncated;
    return .{ .kind = bytes[0], .body = bytes[2..][0..bytes[1]] };
}
test "A9 input parser boundaries retain exact checks refined type and const view" {
    var bytes = [_]u8{ 7, 2, 30, 31 };
    const marker = input.Untrusted([]u8).init(&bytes);
    try t.expect(@TypeOf(marker.readForParse()) == []const u8);
    const header = try marker.parse(@as(usize, 2), parse);
    try t.expectEqual(@as(u8, 7), header.kind);
    try t.expectEqualSlices(u8, &.{ 30, 31 }, header.body);
    try t.expectError(error.LimitExceeded, marker.parse(@as(usize, 1), parse));
    try t.expectError(error.Truncated, input.Untrusted([]const u8).init(bytes[0..3]).parse(@as(usize, 2), parse));
    bytes[2] = 42; // Borrowed refinement does not freeze mutable input.
    try t.expectEqual(@as(u8, 42), header.body[0]);
    const pointer = input.Untrusted(*u8).init(&bytes[0]);
    try t.expect(@TypeOf(pointer.readForParse()) == *const u8);
}
fn parseProperty(_: void, case: *shake.Case) !void {
    var buffer: [256]u8 = undefined;
    // The body's length at the limit, one past it, and one past the input.
    const bytes = shake.gen.mutated(case.source, &buffer, &.{ "\x07\x02\x1e\x1f", "\x00\x00", "\x01\x10" ++ "0123456789abcdef", "\x01\x11" ++ "0123456789abcdefg", "\x01\x03ab" });
    const result = input.Untrusted([]const u8).init(bytes).parse(@as(usize, 16), parse);
    if (result) |header| {
        try t.expect(bytes.len >= 2 and bytes[1] <= 16 and bytes[1] <= bytes.len - 2);
        try t.expectEqual(@as(usize, bytes[1]), header.body.len);
    } else |cause| try t.expect(cause == error.Truncated or cause == error.LimitExceeded);
}
test "A9 parser boundary fuzz target" {
    try shake.check(t.allocator, {}, parseProperty, .{ .cases = 1024, .seed = 0xa9 });
}
const Parsed = struct {
    allocation: []u8,
    gpa: std.mem.Allocator,
    fn deinit(self: *Parsed) void {
        self.gpa.free(self.allocation);
        self.* = undefined;
    }
};
const Ctx = struct { gpa: std.mem.Allocator, fail: bool, cancel: bool };
fn acquiring(ctx: Ctx, bytes: []const u8) (std.mem.Allocator.Error || ParseError)!Parsed {
    const allocation = try ctx.gpa.dupe(u8, bytes);
    errdefer ctx.gpa.free(allocation);
    if (ctx.cancel) return error.Canceled;
    if (ctx.fail) return error.Truncated;
    return .{ .gpa = ctx.gpa, .allocation = allocation };
}
test "A9 parser error and cancellation release acquired resources and retain input" {
    const bytes = "public-schema";
    const marker = input.Untrusted([]const u8).init(bytes);
    try t.expectError(error.Truncated, marker.parse(Ctx{ .gpa = t.allocator, .fail = true, .cancel = false }, acquiring));
    try t.expectError(error.Canceled, marker.parse(Ctx{ .gpa = t.allocator, .fail = false, .cancel = true }, acquiring));
    var parsed = try marker.parse(Ctx{ .gpa = t.allocator, .fail = false, .cancel = false }, acquiring);
    defer parsed.deinit();
    try t.expectEqualStrings(bytes, parsed.allocation);
}

const Text = input.Refined([]const u8, std.unicode.utf8ValidateSlice);

test "a refined value is one its predicate held for, checked at init, at compile time or by an untrusted value's parse" {
    try t.expectEqualStrings("m\u{e4}rz", (try Text.init("m\u{e4}rz")).get());
    try t.expectError(error.Refused, Text.init("m\xe4rz"));
    const fixed: Text = .literal("fixed");
    try t.expectEqualStrings("fixed", fixed.get());
    try t.expectEqual(@sizeOf([]const u8), @sizeOf(Text));
    const Wire = input.Untrusted([]const u8);
    try t.expectEqualStrings("ok", (try Wire.init("ok").parse({}, Text.parse)).get());
    try t.expectError(error.Refused, Wire.init("\xff").parse({}, Text.parse));
    // A mutable slice read off the wire is seen through a view to const, which is what is refined.
    var buffer = [_]u8{ 'a', 'b' };
    try t.expectEqualStrings("ab", (try input.Untrusted([]u8).init(&buffer).parse({}, Text.parse)).get());
}

test "text that is not empty and a float that is finite" {
    const Name = input.NonEmpty(u8);
    try t.expect(Name == input.NonEmpty(u8));
    try t.expectError(error.Refused, Name.init(""));
    try t.expectEqual(@as(u8, 'x'), (try Name.init("x")).get()[0]);
    const Real = input.Finite(f64);
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |value| try t.expectError(error.Refused, Real.init(value));
    for ([_]f64{ 0, -0.0, std.math.floatMax(f64), std.math.floatTrueMin(f64) }) |value| try t.expectEqual(value, (try Real.init(value)).get());
}

test "a predicate over a struct of values refines the whole of it" {
    const Span = struct {
        from: u32,
        to: u32,
        fn ordered(span: @This()) bool {
            return span.from <= span.to;
        }
    };
    const Ordered = input.Refined(Span, Span.ordered);
    try t.expectEqual(@as(u32, 2), (try Ordered.init(.{ .from = 1, .to = 2 })).get().to);
    try t.expectError(error.Refused, Ordered.init(.{ .from = 3, .to = 2 }));
}
