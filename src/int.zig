//! Scalar integers with arithmetic checks in every build mode.
const std = @import("std");
const scalar = @import("scalar.zig");

/// Failed integer sign/width conversion. Floating point is deliberately excluded.
pub const CastError = error{Overflow};

/// `Value` when every `Source` converts to `Target` on every supported target, else `CastError!Value`: a conversion
/// that cannot fail carries no error set. `usize`, `isize`, `c_ulong` and `c_long` count as the narrowest and widest
/// they are anywhere, so `u32` to `usize` and `usize` to `u64` cannot fail and `u64` to `usize` can, on every target
/// alike; `c_char` counts as signed or not.
pub fn Lifted(comptime Source: type, comptime Target: type, comptime Value: type) type {
    return if (scalar.lossless(Source, Target)) Value else CastError!Value;
}

fn CastResult(comptime Target: type, comptime Source: type) type {
    return switch (@typeInfo(Source)) {
        .int => Lifted(Source, Target, Target),
        .comptime_int => CastError!Target,
        else => @compileError("aegis integer cast requires an integer source"),
    };
}

pub inline fn cast(comptime Target: type, source: anytype) CastResult(Target, @TypeOf(source)) {
    scalar.integer(Target);
    switch (@typeInfo(@TypeOf(source))) {
        .int => {
            const Source = @TypeOf(source);
            // Every value fits: a plain widening, with no range check and no error.
            if (comptime scalar.lossless(Source, Target)) return @intCast(source); // safe: every source value fits the target
            if (comptime std.math.maxInt(Source) > std.math.maxInt(Target)) {
                if (source > std.math.maxInt(Target)) return error.Overflow;
            }
            if (comptime std.math.minInt(Source) < std.math.minInt(Target)) {
                if (source < std.math.minInt(Target)) return error.Overflow;
            }
            return @intCast(source); // safe: both relevant target bounds checked above
        },
        .comptime_int => {
            if (source < std.math.minInt(Target) or source > std.math.maxInt(Target)) return error.Overflow;
            return source;
        },
        else => unreachable, // unreachable: `CastResult` rejects every other source
    }
}

/// `source` as `Target`, or null when it does not fit: the one checked narrowing for generic code, where `cast`'s
/// result type (a value where every source converts, an error union otherwise) cannot be written once.
pub inline fn narrow(comptime Target: type, source: anytype) ?Target {
    const result = cast(Target, source);
    return if (@typeInfo(@TypeOf(result)) == .error_union) result catch null else result;
}

/// Checked arithmetic; operands are raw Repr, results remain checked.
pub fn Checked(comptime Repr: type) type {
    scalar.integer(Repr);
    return struct {
        const Self = @This();
        /// The integer the value is held in.
        pub const Representation = Repr;
        /// This scalar as generic code built on any aegis version reads it (README, "Generic code").
        pub const aegis_scalar = .{ .contract = 1, .kind = .checked, .representation = Repr };
        /// Private: use init/raw; Zig reflection can bypass this contract.
        value: Repr,
        pub const AddError = error{ Overflow, Underflow };
        pub const SubError = error{ Overflow, Underflow };
        pub const MulError = error{ Overflow, Underflow };
        pub const DivError = error{ DivisionByZero, Overflow };
        pub const RemError = error{DivisionByZero};
        pub const ShlError = error{ Overflow, Underflow };
        pub inline fn init(value: Repr) Self {
            return .{ .value = value };
        }
        pub inline fn raw(self: Self) Repr {
            return self.value;
        }
        pub inline fn eql(self: Self, other: Self) bool {
            return self.value == other.value;
        }
        pub inline fn compare(self: Self, other: Self) std.math.Order {
            return std.math.order(self.value, other.value);
        }
        pub inline fn add(self: Self, rhs: Repr) AddError!Self {
            const result = @addWithOverflow(self.value, rhs);
            if (result[1] != 0) return if (rhs < 0) error.Underflow else error.Overflow;
            return init(result[0]);
        }
        pub inline fn sub(self: Self, rhs: Repr) SubError!Self {
            const result = @subWithOverflow(self.value, rhs);
            if (result[1] != 0) return if (rhs > 0) error.Underflow else error.Overflow;
            return init(result[0]);
        }
        pub inline fn mul(self: Self, rhs: Repr) MulError!Self {
            const result = @mulWithOverflow(self.value, rhs);
            if (result[1] != 0) return if ((self.value < 0) != (rhs < 0)) error.Underflow else error.Overflow;
            return init(result[0]);
        }
        pub inline fn div(self: Self, rhs: Repr) DivError!Self {
            if (rhs == 0) return error.DivisionByZero;
            if (comptime @typeInfo(Repr).int.signedness == .signed) {
                if (self.value == std.math.minInt(Repr) and rhs == -1) return error.Overflow;
            }
            return init(@divTrunc(self.value, rhs));
        }
        pub inline fn rem(self: Self, rhs: Repr) RemError!Self {
            if (rhs == 0) return error.DivisionByZero;
            if (comptime @typeInfo(Repr).int.signedness == .signed) {
                if (rhs == -1) return init(0); // min/-1 remainder is mathematically zero
            }
            return init(@rem(self.value, rhs));
        }
        /// `amount` is a shift the representation has, by its type, as Zig's own `<<` takes it: one
        /// read from input is narrowed first (`int.cast(std.math.Log2Int(Repr), n)`). Where the
        /// width is not a power of two that type also holds amounts past it, up to 31 for a `u24`:
        /// they shift as any other, the exact result checked.
        pub inline fn shl(self: Self, amount: std.math.Log2Int(Repr)) ShlError!Self {
            const shift = amount;
            // The value's bits and the greatest amount's, so no bit is shifted out before the check.
            const wide = @Int(@typeInfo(Repr).int.signedness, @bitSizeOf(Repr) + (1 << @bitSizeOf(std.math.Log2Int(Repr))));
            const result = @as(wide, self.value) << shift;
            if (result > std.math.maxInt(Repr)) return error.Overflow;
            if (result < std.math.minInt(Repr)) return error.Underflow;
            return init(@intCast(result)); // safe: exact wider shift checked against both repr bounds
        }

        pub inline fn toBytes(self: Self, endian: std.lang.Endian) scalar.Bytes(Repr) {
            return scalar.encode(Repr, self.value, endian);
        }
        pub inline fn fromBytes(data: scalar.Bytes(Repr), endian: std.lang.Endian) Self {
            return init(scalar.decode(Repr, data, endian));
        }
    };
}

/// Explicit clamping policy, never an implicit promotion from Checked.
pub fn Saturating(comptime Repr: type) type {
    scalar.integer(Repr);
    return struct {
        const Self = @This();
        /// The integer the value is held in.
        pub const Representation = Repr;
        /// This scalar as generic code built on any aegis version reads it (README, "Generic code").
        pub const aegis_scalar = .{ .contract = 1, .kind = .saturating, .representation = Repr };
        /// Private: use init/raw.
        value: Repr,
        pub const DivError = error{DivisionByZero};
        pub const RemError = error{DivisionByZero};
        pub inline fn init(value: Repr) Self {
            return .{ .value = value };
        }
        pub inline fn raw(self: Self) Repr {
            return self.value;
        }
        pub inline fn eql(self: Self, other: Self) bool {
            return self.value == other.value;
        }
        pub inline fn compare(self: Self, other: Self) std.math.Order {
            return std.math.order(self.value, other.value);
        }
        pub inline fn add(self: Self, rhs: Repr) Self {
            return init(self.value +| rhs);
        }
        pub inline fn sub(self: Self, rhs: Repr) Self {
            return init(self.value -| rhs);
        }
        pub inline fn mul(self: Self, rhs: Repr) Self {
            return init(self.value *| rhs);
        }
        pub inline fn div(self: Self, rhs: Repr) DivError!Self {
            if (rhs == 0) return error.DivisionByZero;
            if (comptime @typeInfo(Repr).int.signedness == .signed) {
                if (self.value == std.math.minInt(Repr) and rhs == -1) return init(std.math.maxInt(Repr));
            }
            return init(@divTrunc(self.value, rhs));
        }
        pub inline fn rem(self: Self, rhs: Repr) RemError!Self {
            return init((try Checked(Repr).init(self.value).rem(rhs)).raw());
        }
        /// `amount` typed as `Checked.shl` takes it; the result saturates, so nothing fails.
        pub inline fn shl(self: Self, amount: std.math.Log2Int(Repr)) Self {
            const checked = Checked(Repr).init(self.value).shl(amount) catch |err| switch (err) {
                error.Overflow => return init(std.math.maxInt(Repr)),
                error.Underflow => return init(std.math.minInt(Repr)),
            };
            return init(checked.raw());
        }

        pub inline fn toBytes(self: Self, endian: std.lang.Endian) scalar.Bytes(Repr) {
            return scalar.encode(Repr, self.value, endian);
        }
        pub inline fn fromBytes(data: scalar.Bytes(Repr), endian: std.lang.Endian) Self {
            return init(scalar.decode(Repr, data, endian));
        }
    };
}

/// Counting round a range: `min` follows `max`. Positions and residues are taken modulo the number of
/// values in the range, in unsigned integers of the representation's own width.
fn Cycle(comptime Repr: type, comptime min: Repr, comptime max: Repr) type {
    return struct {
        const Word = @Int(.unsigned, @bitSizeOf(Repr));
        /// Every value of `Repr`: its own wrapping operators count round this range, whose size `Word`
        /// does not hold.
        const whole = min == std.math.minInt(Repr) and max == std.math.maxInt(Repr);
        const size: Word = @as(comptime_int, max) - @as(comptime_int, min) + 1;

        fn residue(value: Repr) Word {
            const magnitude: Word = @abs(value) % size;
            return if (value < 0 and magnitude != 0) size - magnitude else magnitude;
        }
        fn position(value: Repr) Word {
            return @as(Word, @bitCast(value)) -% @as(Word, @bitCast(min));
        }
        fn at(place: Word) Repr {
            return @bitCast(@as(Word, @bitCast(min)) +% place);
        }
        fn plus(a: Word, b: Word) Word {
            return if (a >= size - b) a - (size - b) else a + b;
        }
        fn minus(a: Word, b: Word) Word {
            return if (a >= b) a - b else a + (size - b);
        }
        fn times(a: Word, b: Word) Word {
            if (comptime @bitSizeOf(Word) <= 64) {
                const Wide = @Int(.unsigned, 2 * @bitSizeOf(Word));
                return @intCast((@as(Wide, a) * b) % size); // safe: a remainder of size, which Word holds
            }
            // No target divides 256 bits: the product is built a bit at a time, reduced at each.
            var product: Word = 0;
            var addend = a;
            var left = b;
            while (left != 0) : (left >>= 1) {
                if (left & 1 != 0) product = plus(product, addend);
                addend = plus(addend, addend);
            }
            return product;
        }
        fn add(value: Repr, rhs: Repr) Repr {
            return if (comptime whole) value +% rhs else at(plus(position(value), residue(rhs)));
        }
        fn sub(value: Repr, rhs: Repr) Repr {
            return if (comptime whole) value -% rhs else at(minus(position(value), residue(rhs)));
        }
        fn mul(value: Repr, rhs: Repr) Repr {
            return if (comptime whole) value *% rhs else at(minus(times(residue(value), residue(rhs)), residue(min)));
        }
    };
}

/// The bytes `value` takes in decimal, its sign included.
fn decimalLen(comptime value: comptime_int) usize {
    comptime {
        var len: usize = @intFromBool(value < 0);
        var left = @abs(value);
        while (true) {
            len += 1;
            left = @divTrunc(left, 10);
            if (left == 0) return len;
        }
    }
}

/// What `Ranged.convert` returns: `Target` where it holds the whole range, `InitError!Target` where it
/// holds part of it.
fn Converted(comptime min: comptime_int, comptime max: comptime_int, comptime Target: type) type {
    const wanted = "a ranged integer converts to another int.Ranged, not to " ++ @typeName(Target);
    if (@typeInfo(Target) != .@"enum" or !@hasDecl(Target, "aegis_scalar")) @compileError(wanted);
    const declared = Target.aegis_scalar;
    if (declared.contract != 1 or declared.kind != .ranged) @compileError(wanted);
    if (declared.minimum > max or declared.maximum < min)
        @compileError(std.fmt.comptimePrint("{d} to {d} and {d} to {d} share no value", .{ min, max, declared.minimum, declared.maximum }));
    return if (declared.minimum <= min and max <= declared.maximum) Target else error{OutOfRange}!Target;
}

/// Inclusive compile-time bounds; operations validate representation overflow before range.
pub fn Ranged(comptime Repr: type, comptime min: Repr, comptime max: Repr) type {
    scalar.abiInteger(Repr);
    if (min > max) @compileError("aegis ranged integer requires min <= max");
    return enum(Repr) {
        const Self = @This();
        /// The integer the value is held in.
        pub const Representation = Repr;
        /// This scalar as generic code built on any aegis version reads it (README, "Generic code").
        pub const aegis_scalar = .{ .contract = 1, .kind = .ranged, .representation = Repr, .minimum = min, .maximum = max };
        /// The smallest value `init` accepts.
        pub const minimum: Repr = min;
        /// The largest value `init` accepts.
        pub const maximum: Repr = max;
        /// Private: use init/raw; foreign construction must validate again.
        _,
        pub const InitError = error{OutOfRange};
        pub const AddError = Checked(Repr).AddError || InitError;
        pub const SubError = Checked(Repr).SubError || InitError;
        pub const MulError = Checked(Repr).MulError || InitError;
        pub const DivError = Checked(Repr).DivError || InitError;
        pub const RemError = Checked(Repr).RemError || InitError;
        pub const ShlError = Checked(Repr).ShlError || InitError;
        /// `Malformed` for text that is no whole number, `OutOfRange` for a number outside the range.
        pub const ParseError = error{Malformed} || InitError;
        /// The most bytes `format` writes, exactly, for a buffer that holds any value of this type.
        pub const max_text_len: usize = @max(decimalLen(min), decimalLen(max));
        const cycle = Cycle(Repr, min, max);
        pub fn init(value: Repr) InitError!Self {
            if (value < min or value > max) return error.OutOfRange;
            return @fromBackingInt(value);
        }
        /// The value of the range nearest to `value`, an integer of any type: no error, for any input. For
        /// a setting where too much means the most there is; where it means a mistake, `init`.
        pub fn clamp(value: anytype) Self {
            const Source = @TypeOf(value);
            const low: comptime_int = min;
            const high: comptime_int = max;
            switch (@typeInfo(Source)) {
                .comptime_int => return comptime @fromBackingInt(@as(Repr, @min(@max(value, low), high))),
                .int => {},
                else => @compileError("clamp takes an integer, not " ++ @typeName(Source)),
            }
            if (comptime std.math.maxInt(Source) < low) {
                return @fromBackingInt(min);
            } else if (comptime std.math.minInt(Source) > high) {
                return @fromBackingInt(max);
            } else {
                // Each bound is compared only where Source reaches past it, so it is a Source there.
                if (comptime std.math.minInt(Source) < low) if (value < low) return @fromBackingInt(min);
                if (comptime std.math.maxInt(Source) > high) if (value > high) return @fromBackingInt(max);
                return @fromBackingInt(@as(Repr, @intCast(value))); // safe: between min and max, both of Repr
            }
        }
        /// A value known at compile time, checked there: one out of range does not compile. For a default
        /// or a constant, `.literal(8)` where `init` would need a `catch`.
        pub fn literal(comptime value: Repr) Self {
            comptime if (value < min or value > max) @compileError(std.fmt.comptimePrint("{d} is outside the range {d} to {d}", .{ value, min, max }));
            return @fromBackingInt(value);
        }
        pub fn raw(self: Self) Repr {
            return @backingInt(self);
        }
        pub fn eql(self: Self, other: Self) bool {
            return @backingInt(self) == @backingInt(other);
        }
        pub fn compare(self: Self, other: Self) std.math.Order {
            return std.math.order(@backingInt(self), @backingInt(other));
        }
        /// The value as a `Target` that holds the whole range, `u5` for an hour of the day: no error
        /// and no check, where `int.cast` from `Repr` would have one. A range `Target` does not hold
        /// whole is a compile error.
        pub fn widen(self: Self, comptime Target: type) Target {
            comptime if (@typeInfo(Target) != .int or min < std.math.minInt(Target) or max > std.math.maxInt(Target))
                @compileError(std.fmt.comptimePrint("{d} to {d} does not fit {s}", .{ min, max, @typeName(Target) }));
            return @intCast(@backingInt(self)); // safe: the range fits Target, checked above at compile time
        }
        /// The value in another range, a wider or a narrower `int.Ranged` of any representation and any
        /// aegis copy. No error and no check where `Target` holds this whole range, `OutOfRange` for a
        /// value it does not hold otherwise; two ranges with no value in common do not compile.
        pub fn convert(self: Self, comptime Target: type) Converted(min, max, Target) {
            const bounds = Target.aegis_scalar;
            const value = @backingInt(self);
            const low: comptime_int = bounds.minimum;
            const high: comptime_int = bounds.maximum;
            // A bound inside this range is a Repr; one outside it holds for every value.
            if (comptime low > min) if (value < low) return error.OutOfRange;
            if (comptime high < max) if (value > high) return error.OutOfRange;
            return @as(Target, @fromBackingInt(@as(Target.Representation, @intCast(value)))); // safe: within Target's bounds, checked above
        }
        pub fn add(self: Self, rhs: Repr) AddError!Self {
            return init((try Checked(Repr).init(@backingInt(self)).add(rhs)).raw());
        }
        pub fn sub(self: Self, rhs: Repr) SubError!Self {
            return init((try Checked(Repr).init(@backingInt(self)).sub(rhs)).raw());
        }
        pub fn mul(self: Self, rhs: Repr) MulError!Self {
            return init((try Checked(Repr).init(@backingInt(self)).mul(rhs)).raw());
        }
        pub fn div(self: Self, rhs: Repr) DivError!Self {
            return init((try Checked(Repr).init(@backingInt(self)).div(rhs)).raw());
        }
        pub fn rem(self: Self, rhs: Repr) RemError!Self {
            return init((try Checked(Repr).init(@backingInt(self)).rem(rhs)).raw());
        }
        pub fn shl(self: Self, amount: std.math.Log2Int(Repr)) ShlError!Self {
            return init((try Checked(Repr).init(@backingInt(self)).shl(amount)).raw());
        }
        /// The sum, held at the end of the range it runs past.
        pub fn saturatingAdd(self: Self, rhs: Repr) Self {
            return clamp(@backingInt(self) +| rhs);
        }
        /// The difference, held at the end of the range it runs past.
        pub fn saturatingSub(self: Self, rhs: Repr) Self {
            return clamp(@backingInt(self) -| rhs);
        }
        /// The product, held at the end of the range it runs past.
        pub fn saturatingMul(self: Self, rhs: Repr) Self {
            return clamp(@backingInt(self) *| rhs);
        }
        /// The sum counted round the range, where `minimum` follows `maximum`: 22 o'clock and 3 hours is 1
        /// o'clock. The range's size is the modulus, not the representation's.
        pub fn wrappingAdd(self: Self, rhs: Repr) Self {
            return @fromBackingInt(cycle.add(@backingInt(self), rhs));
        }
        /// The difference counted round the range, where `maximum` comes before `minimum`.
        pub fn wrappingSub(self: Self, rhs: Repr) Self {
            return @fromBackingInt(cycle.sub(@backingInt(self), rhs));
        }
        /// The one value of the range that differs from the product by a whole number of turns round it.
        pub fn wrappingMul(self: Self, rhs: Repr) Self {
            return @fromBackingInt(cycle.mul(@backingInt(self), rhs));
        }
        /// Reads the number in decimal: digits, after a `-` where it is negative, and nothing else: no
        /// `+`, no space, no separator, no other base. Leading zeros are read.
        pub fn parse(text: []const u8) ParseError!Self {
            const Word = @Int(.unsigned, @bitSizeOf(Repr));
            const negative = text.len != 0 and text[0] == '-';
            const digits = text[@intFromBool(negative)..];
            if (digits.len == 0) return error.Malformed;
            var magnitude: Word = 0;
            var past = false; // the number is longer than Word holds; what follows must still be digits
            for (digits) |byte| {
                if (!std.ascii.isDigit(byte)) return error.Malformed;
                const shifted = @mulWithOverflow(magnitude, 10);
                const next = @addWithOverflow(shifted[0], byte - '0');
                past = past or shifted[1] != 0 or next[1] != 0;
                magnitude = next[0];
            }
            // The least value's magnitude, zero in an unsigned representation.
            const least: Word = comptime -@as(comptime_int, std.math.minInt(Repr));
            if (past or magnitude > if (negative) least else @as(Word, std.math.maxInt(Repr))) return error.OutOfRange;
            return init(@bitCast(if (negative) 0 -% magnitude else magnitude));
        }
        /// Writes the number in decimal, as `parse` reads it back.
        pub fn format(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            return w.print("{d}", .{@backingInt(self)});
        }
        pub fn toBytes(self: Self, endian: std.lang.Endian) scalar.Bytes(Repr) {
            return scalar.encode(Repr, @backingInt(self), endian);
        }
        pub fn fromBytes(data: scalar.Bytes(Repr), endian: std.lang.Endian) InitError!Self {
            return init(scalar.decode(Repr, data, endian));
        }
    };
}
