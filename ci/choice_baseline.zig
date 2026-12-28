//! Independent handwritten equivalent byte-mask baseline with the same checks/barriers.
const std = @import("std");
pub inline fn barrier(comptime T: type, v: T) T {
    return asm volatile (""
        : [out] "=r" (-> T),
        : [in] "0" (v),
    );
}
pub const Bit = packed struct(u1) { value: u1 };
pub inline fn bit(v: u32) Bit {
    return .{ .value = @truncate(barrier(u32, v)) }; // safe: callers establish a one-bit kernel invariant
}
pub inline fn equal(a: []const u8, b: []const u8) error{LengthMismatch}!Bit {
    @setRuntimeSafety(true);
    if (a.len != b.len) return error.LengthMismatch;
    return equalKernel(a, b);
}
/// `equal` of two arrays of one public length, which no length can fail: the shape `s.equal`
/// takes, through the same kernel, as `s.equal` and `s.equalBytes` share theirs.
pub inline fn equalFixed(comptime N: usize, a: *const [N]u8, b: *const [N]u8) Bit {
    return equalKernel(a, b);
}
inline fn equalKernel(a: []const u8, b: []const u8) Bit {
    @setRuntimeSafety(true);
    const x: []const volatile u8 = a;
    const y: []const volatile u8 = b;
    var acc: u32 = 0;
    for (x, y) |xi, yi| acc |= xi ^ yi;
    return bit(((barrier(u32, acc) -% 1) >> 8) & 1);
}
pub inline fn order(comptime N: usize, endian: std.lang.Endian, a: *const [N]u8, b: *const [N]u8) struct { lt: Bit, eq: Bit, gt: Bit } {
    @setRuntimeSafety(true);
    const x: *const volatile [N]u8 = a;
    const y: *const volatile [N]u8 = b;
    var eq: u32 = 1;
    var lt: u32 = 0;
    var gt: u32 = 0;
    for (0..N) |j| {
        const i = if (endian == .big) j else N - 1 - j;
        const av: u32 = x[i];
        const bv: u32 = y[i];
        lt |= (((av -% bv) >> 8) & 1) & eq;
        gt |= (((bv -% av) >> 8) & 1) & eq;
        eq &= (((av ^ bv) -% 1) >> 8) & 1;
    }
    return .{ .lt = bit(lt), .eq = bit(eq), .gt = bit(gt) };
}
/// The registers an integer of any width is worked in: one of 32 or 64 bits, or two of 64.
fn Register(comptime T: type) type {
    return if (@bitSizeOf(T) >= 64) u64 else u32;
}
inline fn registers(comptime T: type, flip: @Int(.unsigned, @bitSizeOf(T)), v: T) [if (@bitSizeOf(T) == 128) 2 else 1]Register(T) {
    const bits = @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(v)) ^ flip; // safe: same-width integer representation
    return if (@bitSizeOf(T) == 128) .{ @truncate(bits), @truncate(bits >> 64) } else .{bits};
}
inline fn zero(comptime R: type, v: R) u32 {
    const x = barrier(R, v);
    return barrier(u32, @truncate((x | (0 -% x)) >> (@bitSizeOf(R) - 1))) ^ 1; // safe: the top bit alone
}
inline fn below(comptime R: type, v: R, w: R) u32 {
    const x = barrier(R, v);
    const y = barrier(R, w);
    return barrier(u32, @truncate(((~x & y) | (~(x ^ y) & (x -% y))) >> (@bitSizeOf(R) - 1))); // safe: the top bit alone
}
pub inline fn equalInt(comptime T: type, a: T, b: T) Bit {
    const x = registers(T, 0, a);
    const y = registers(T, 0, b);
    return bit(zero(Register(T), if (@bitSizeOf(T) == 128) (x[0] ^ y[0]) | (x[1] ^ y[1]) else x[0] ^ y[0]));
}
pub inline fn orderInt(comptime T: type, a: T, b: T) struct { lt: Bit, eq: Bit, gt: Bit } {
    const R = Register(T);
    // A signed order is the unsigned one with the sign bits turned over.
    const flip = if (@typeInfo(T).int.signedness == .signed) 1 << (@bitSizeOf(T) - 1) else 0;
    const x = registers(T, flip, a);
    const y = registers(T, flip, b);
    const top = x.len - 1;
    var lt = below(R, x[top], y[top]) & 1;
    var gt = below(R, y[top], x[top]) & 1;
    var eq = zero(R, x[top] ^ y[top]) & 1;
    if (@bitSizeOf(T) == 128) {
        lt |= below(R, x[0], y[0]) & eq;
        gt |= below(R, y[0], x[0]) & eq;
        eq &= zero(R, x[0] ^ y[0]);
    }
    return .{ .lt = bit(lt), .eq = bit(eq), .gt = bit(gt) };
}
pub inline fn swapInt(comptime T: type, choice: Bit, a: *T, b: *T) void {
    const x = a.*;
    const y = b.*;
    a.* = selectInt(T, choice, x, y);
    b.* = selectInt(T, choice, y, x);
}
pub inline fn swapBytes(comptime N: usize, choice: Bit, a: *[N]u8, b: *[N]u8) error{PartialOverlap}!void {
    @setRuntimeSafety(true);
    if (overlap(N, @intFromPtr(a), @intFromPtr(b))) return error.PartialOverlap; // safe: public live addresses
    const mask = barrier(u32, 0 -% @as(u32, choice.value));
    const x: *const volatile [N]u8 = a;
    const y: *const volatile [N]u8 = b;
    for (0..N) |i| {
        const av: u32 = x[i];
        const bv: u32 = y[i];
        const turned = (av ^ bv) & mask;
        a[i] = @truncate(av ^ turned); // safe: byte result
        b[i] = @truncate(bv ^ turned); // safe: byte result
    }
}
pub inline fn selectInt(comptime T: type, choice: Bit, a: T, b: T) T {
    if (comptime @bitSizeOf(T) == 128) {
        const p = registers(T, 0, a);
        const q = registers(T, 0, b);
        const high = selectInt(u64, choice, p[1], q[1]);
        return @bitCast((@as(u128, high) << 64) | selectInt(u64, choice, p[0], q[0])); // safe: every T bit pattern is valid
    }
    const unsigned = @Int(.unsigned, @bitSizeOf(T));
    const register = if (@bitSizeOf(T) == 64) u64 else u32;
    const mask = barrier(register, 0 -% @as(register, choice.value));
    const inverse = barrier(register, ~mask);
    const x: unsigned = @bitCast(a); // safe: same-width integer representation
    const y: unsigned = @bitCast(b); // safe: same-width integer representation
    const v: unsigned = @truncate((@as(register, x) & inverse) | (@as(register, y) & mask)); // safe: retain T's width
    return @bitCast(v); // safe: every T bit pattern is valid
}
pub inline fn selectBytes(comptime N: usize, choice: Bit, out: *[N]u8, a: *const [N]u8, b: *const [N]u8) error{PartialOverlap}!void {
    @setRuntimeSafety(true);
    const d = @intFromPtr(out); // safe: public live address validation
    const xaddr = @intFromPtr(a); // safe: public live address
    const yaddr = @intFromPtr(b); // safe: public live address
    if (overlap(N, d, xaddr) or overlap(N, d, yaddr)) return error.PartialOverlap;
    const mask = barrier(u32, 0 -% @as(u32, choice.value));
    const inverse = barrier(u32, ~mask);
    const x: *const volatile [N]u8 = a;
    const y: *const volatile [N]u8 = b;
    for (0..N) |i| {
        const av = x[i];
        const bv = y[i];
        out[i] = @truncate((@as(u32, av) & inverse) | (@as(u32, bv) & mask));
    } // safe: byte result
}
inline fn overlap(comptime N: usize, a: usize, b: usize) bool {
    if (a == b or N == 0) return false;
    return if (a > b) a - b < N else b - a < N;
}
