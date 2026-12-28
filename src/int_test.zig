const std = @import("std");
const int = @import("int.zig");
const narrow = int.narrow;

test "narrow gives null where cast gives Overflow, and the value where every source fits" {
    try std.testing.expectEqual(@as(?u8, 200), narrow(u8, @as(u32, 200)));
    try std.testing.expectEqual(@as(?u8, null), narrow(u8, @as(u32, 256)));
    try std.testing.expectEqual(@as(?u8, null), narrow(u8, @as(i32, -1)));
    try std.testing.expectEqual(@as(?i8, -128), narrow(i8, @as(i64, -128)));
    try std.testing.expectEqual(@as(?i8, null), narrow(i8, @as(i64, -129)));
    // A widening cannot fail; the result is still the optional.
    try std.testing.expectEqual(@as(?u64, 7), narrow(u64, @as(u32, 7)));
    try std.testing.expectEqual(@as(?usize, 9), narrow(usize, @as(u32, 9)));
    try std.testing.expectEqual(@as(?u8, 255), narrow(u8, 255));
    try std.testing.expectEqual(@as(?u8, null), narrow(u8, 256));
}

/// Generic over the source: one function narrows what `cast` types two ways.
fn narrowAny(comptime T: type, comptime Target: type, value: T) ?Target {
    return narrow(Target, value);
}

test "narrow is written once for generic code over any integer pair" {
    try std.testing.expectEqual(@as(?u16, 300), narrowAny(u64, u16, 300));
    try std.testing.expectEqual(@as(?u16, null), narrowAny(u64, u16, 70000));
    try std.testing.expectEqual(@as(?u64, 65535), narrowAny(u16, u64, 65535));
    try std.testing.expectEqual(@as(?i32, 5), narrowAny(u8, i32, 5));
}

const Small = int.Ranged(i8, -3, 5);
const Hour = int.Ranged(u8, 0, 23);

test "a ranged integer clamps an integer of any type to its nearest end" {
    try std.testing.expectEqual(Small.literal(5), Small.clamp(@as(u64, std.math.maxInt(u64))));
    try std.testing.expectEqual(Small.literal(-3), Small.clamp(@as(i128, std.math.minInt(i128))));
    try std.testing.expectEqual(Small.literal(2), Small.clamp(@as(u3, 2)));
    try std.testing.expectEqual(Small.literal(-1), Small.clamp(@as(i64, -1)));
    try std.testing.expectEqual(Small.literal(5), Small.clamp(6));
    try std.testing.expectEqual(Small.literal(-3), Small.clamp(-1000));
    // A source whose every value lies on one side of the range.
    const High = int.Ranged(u16, 1000, 2000);
    var byte: u8 = 255;
    _ = &byte;
    try std.testing.expectEqual(High.literal(1000), High.clamp(byte));
    const Low = int.Ranged(i32, -20, -10);
    try std.testing.expectEqual(Low.literal(-10), Low.clamp(byte));
    const Whole = int.Ranged(u128, 0, std.math.maxInt(u128));
    try std.testing.expectEqual(Whole.literal(0), Whole.clamp(@as(i8, -1)));
}

/// Every value and every operand of a range over an 8-bit representation, against the same sum in 32 bits.
fn expectPolicies(comptime R: type) !void {
    const Repr = R.Representation;
    const min: i32 = R.minimum;
    const max: i32 = R.maximum;
    const size = max - min + 1;
    var value = min;
    while (value <= max) : (value += 1) {
        const ranged = try R.init(@intCast(value));
        var rhs: i32 = std.math.minInt(Repr);
        while (rhs <= std.math.maxInt(Repr)) : (rhs += 1) {
            const by: Repr = @intCast(rhs);
            for ([_]i32{ value + rhs, value - rhs, value * rhs }, [_]R{ ranged.saturatingAdd(by), ranged.saturatingSub(by), ranged.saturatingMul(by) }, [_]R{ ranged.wrappingAdd(by), ranged.wrappingSub(by), ranged.wrappingMul(by) }) |exact, held, turned| {
                try std.testing.expectEqual(std.math.clamp(exact, min, max), @as(i32, held.raw()));
                try std.testing.expectEqual(min + @mod(exact - min, size), @as(i32, turned.raw()));
            }
        }
    }
}

test "saturating and wrapping arithmetic keep to the range for every value and operand" {
    try expectPolicies(Small);
    try expectPolicies(Hour);
    try expectPolicies(int.Ranged(u8, 200, 255));
    try expectPolicies(int.Ranged(i8, -128, -100));
    try expectPolicies(int.Ranged(i8, 7, 7));
    try expectPolicies(int.Ranged(i8, -128, 126));
    try expectPolicies(int.Ranged(i8, -128, 127));
    try expectPolicies(int.Ranged(u8, 0, 255));
    try std.testing.expectEqual(Hour.literal(1), Hour.literal(22).wrappingAdd(3));
    try std.testing.expectEqual(Hour.literal(23), Hour.literal(0).wrappingSub(1));
}

test "wrapping arithmetic at 64 and 128 bits loses no bit of a sum or a product" {
    const max64 = std.math.maxInt(u64);
    const Most = int.Ranged(u64, 0, max64 - 1); // the modulus is 2^64 - 1
    // 2^63 * 2 is 2^64, one more than the modulus.
    try std.testing.expectEqual(Most.literal(1), Most.literal(1 << 63).wrappingMul(2));
    try std.testing.expectEqual(Most.literal(max64 - 2), Most.literal(max64 - 1).wrappingAdd(max64 - 1));
    const max128 = std.math.maxInt(u128);
    const Wide = int.Ranged(u128, 0, max128 - 1); // the modulus is 2^128 - 1
    // 2^64 * 2^64 is 2^128, one more than the modulus; (m - 1)^2 is 1 modulo m.
    try std.testing.expectEqual(Wide.literal(1), Wide.literal(1 << 64).wrappingMul(1 << 64));
    try std.testing.expectEqual(Wide.literal(1), Wide.literal(max128 - 1).wrappingMul(max128 - 1));
    try std.testing.expectEqual(Wide.literal(max128 - 2), Wide.literal(max128 - 1).wrappingAdd(max128 - 1));
    const Signed = int.Ranged(i128, -1, std.math.maxInt(i128)); // the modulus is 2^127 + 1
    try std.testing.expectEqual(Signed.literal(std.math.maxInt(i128)), Signed.literal(-1).wrappingSub(1));
    try std.testing.expectEqual(Signed.literal(-1), Signed.literal(std.math.maxInt(i128)).wrappingAdd(1));
    // -2^127 is 1 modulo 2^127 + 1.
    try std.testing.expectEqual(Signed.literal(1), Signed.literal(1).wrappingMul(std.math.minInt(i128)));
}

test "a range converts to another with an error only where a value may not fit" {
    comptime std.debug.assert(@TypeOf(Small.literal(1).convert(int.Ranged(i64, -3, 5))) == int.Ranged(i64, -3, 5));
    comptime std.debug.assert(@TypeOf(Small.literal(1).convert(Hour)) == error{OutOfRange}!Hour);
    try std.testing.expectEqual(int.Ranged(i64, -10, 10).literal(-3), Small.literal(-3).convert(int.Ranged(i64, -10, 10)));
    try std.testing.expectEqual(Hour.literal(5), try Small.literal(5).convert(Hour));
    try std.testing.expectError(error.OutOfRange, Small.literal(-1).convert(Hour));
    try std.testing.expectError(error.OutOfRange, Hour.literal(6).convert(Small));
    // Inside the range on both sides.
    const Middle = int.Ranged(u8, 8, 17);
    try std.testing.expectError(error.OutOfRange, Hour.literal(7).convert(Middle));
    try std.testing.expectEqual(Middle.literal(8), try Hour.literal(8).convert(Middle));
    try std.testing.expectEqual(Middle.literal(17), try Hour.literal(17).convert(Middle));
    try std.testing.expectError(error.OutOfRange, Hour.literal(18).convert(Middle));
}

test "a ranged integer reads plain decimal text and tells no number from one out of range" {
    try std.testing.expectEqual(Hour.literal(7), try Hour.parse("7"));
    try std.testing.expectEqual(Hour.literal(7), try Hour.parse("007"));
    try std.testing.expectEqual(Small.literal(-3), try Small.parse("-3"));
    try std.testing.expectEqual(Small.literal(0), try Small.parse("-0"));
    for ([_][]const u8{ "", "-", "+7", " 7", "7 ", "1_0", "0x7", "--1", "7.0", "٣", "99999999999999999999999x" }) |text|
        try std.testing.expectError(error.Malformed, Small.parse(text));
    for ([_][]const u8{ "24", "255", "256", "2550", "-1", "99999999999999999999999" }) |text|
        try std.testing.expectError(error.OutOfRange, Hour.parse(text));
    for ([_][]const u8{ "6", "-4", "-128", "-129", "128", "-256" }) |text|
        try std.testing.expectError(error.OutOfRange, Small.parse(text));
    const Least = int.Ranged(i128, std.math.minInt(i128), std.math.maxInt(i128));
    try std.testing.expectEqual(Least.minimum, (try Least.parse("-170141183460469231731687303715884105728")).raw());
    try std.testing.expectError(error.OutOfRange, Least.parse("-170141183460469231731687303715884105729"));
}

test "every value of a range reads back from its text, the longest of max_text_len bytes" {
    inline for (.{ Small, Hour, int.Ranged(i8, -128, 127), int.Ranged(i16, -12, 4000), int.Ranged(u8, 5, 5) }) |R| {
        var longest: usize = 0;
        var value: i32 = R.minimum;
        while (value <= R.maximum) : (value += 1) {
            var buffer: [R.max_text_len]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buffer);
            const ranged = try R.init(@intCast(value));
            try w.print("{f}", .{ranged});
            longest = @max(longest, w.buffered().len);
            try std.testing.expectEqual(ranged, try R.parse(w.buffered()));
        }
        try std.testing.expectEqual(R.max_text_len, longest);
    }
}
