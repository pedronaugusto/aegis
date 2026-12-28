//! Byte-mask kernels. They compile for every target; the builds whose lowering
//! `zig build check-choices` inspects are listed in profiles.zig (docs/design.md).
const std = @import("std");
const assert = @import("../assert.zig");
const builtin = @import("builtin");
const profiles = @import("profiles.zig");
const registers = @import("registers.zig");

/// Copyable one-bit decision. Explicit casts can bypass this API in Zig.
pub const Choice = packed struct(u1) {
    aegis_bit: u1,
    pub const FromBitError = error{InvalidBit};
    /// Whether this build is one whose lowering of these kernels `zig build check-choices`
    /// inspects: the LLVM backend of Zig 0.17.1, a listed target and CPU model with
    /// that model's own features, and side-channel mitigations on. Other builds run the same source,
    /// without that evidence; a caller that requires it asserts this at compile time.
    pub const audited: bool = auditedBuild();
    /// The imported bit is PUBLIC; invalid values are rejected in every mode.
    pub inline fn fromBit(bit: u8) FromBitError!Choice {
        if (bit > 1) return error.InvalidBit;
        return fromKernel(bit);
    }
    pub inline fn @"and"(self: Choice, other: Choice) Choice {
        return fromKernel(@as(u32, self.aegis_bit & other.aegis_bit));
    }
    pub inline fn @"or"(self: Choice, other: Choice) Choice {
        return fromKernel(@as(u32, self.aegis_bit | other.aegis_bit));
    }
    pub inline fn xor(self: Choice, other: Choice) Choice {
        return fromKernel(@as(u32, self.aegis_bit ^ other.aegis_bit));
    }
    pub inline fn not(self: Choice) Choice {
        return fromKernel(@as(u32, self.aegis_bit ^ 1));
    }
    /// Only this explicit boundary releases a verdict for branching or logging.
    pub inline fn declassify(self: Choice, comptime reason: []const u8) bool {
        if (comptime std.mem.trim(u8, reason, " \t\r\n").len == 0) @compileError("Choice declassification requires a nonempty reason");
        return self.aegis_bit != 0;
    }
    /// Zero chooses a; one chooses b. Both inputs must already be initialized.
    pub inline fn selectInt(self: Choice, comptime T: type, a: T, b: T) T {
        const info = @typeInfo(T);
        if (info != .int) @compileError("Choice selectInt requires a fixed-width integer");
        const bits = info.int.bits;
        if (bits != 8 and bits != 16 and bits != 32 and bits != 64 and bits != 128) @compileError("Choice selectInt supports only 8/16/32/64-bit integers, and 128-bit ones as two words");
        if (comptime bits == 128) {
            const p = split(T, a, false);
            const q = split(T, b, false);
            return @bitCast((@as(u128, self.selectInt(u64, p[1], q[1])) << 64) | self.selectInt(u64, p[0], q[0])); // safe: every 128-bit pattern is valid
        }
        const unsigned = @Int(.unsigned, bits);
        const register = if (bits == 64) u64 else u32;
        const mask = barrier(register, 0 -% @as(register, self.aegis_bit));
        const inverse = barrier(register, ~mask);
        const x: unsigned = @bitCast(a); // safe: same-width representation, including signed integers
        const y: unsigned = @bitCast(b); // safe: same-width representation
        const value: unsigned = @truncate((@as(register, x) & inverse) | (@as(register, y) & mask)); // safe: retain exactly T's bits
        return @bitCast(value); // safe: every same-width integer bit pattern is valid
    }
    pub inline fn selectBytes(self: Choice, comptime N: usize, out: *[N]u8, a: *const [N]u8, b: *const [N]u8) SelectError!void {
        @setRuntimeSafety(true);
        if (partialOverlap(N, out, a) or partialOverlap(N, out, b)) return error.PartialOverlap;
        const mask = barrier(u32, 0 -% @as(u32, self.aegis_bit));
        const inverse = barrier(u32, ~mask);
        const x: *const volatile [N]u8 = a;
        const y: *const volatile [N]u8 = b;
        for (0..N) |i| {
            // Volatile loads of BOTH inputs precede the store, including exact aliases.
            const av = x[i];
            const bv = y[i];
            out[i] = @truncate((@as(u32, av) & inverse) | (@as(u32, bv) & mask)); // safe: byte result
        }
    }
    /// Exchanges the two integers when the choice is one, and writes both back as they were when it is
    /// zero: both are read and written either way. The two may be one.
    pub inline fn swapInt(self: Choice, comptime T: type, a: *T, b: *T) void {
        const x = a.*;
        const y = b.*;
        a.* = self.selectInt(T, x, y);
        b.* = self.selectInt(T, y, x);
    }
    /// `swapInt` for `N` bytes in place. The two may be one; `PartialOverlap` for two that share only
    /// some of their bytes, before anything is written.
    pub inline fn swapBytes(self: Choice, comptime N: usize, a: *[N]u8, b: *[N]u8) SelectError!void {
        @setRuntimeSafety(true);
        if (partialOverlap(N, a, b)) return error.PartialOverlap;
        const mask = barrier(u32, 0 -% @as(u32, self.aegis_bit));
        const x: *const volatile [N]u8 = a;
        const y: *const volatile [N]u8 = b;
        for (0..N) |i| {
            // Volatile loads of BOTH precede the stores, including exact aliases, which differ in nothing.
            const av: u32 = x[i];
            const bv: u32 = y[i];
            const difference = (av ^ bv) & mask;
            a[i] = @truncate(av ^ difference); // safe: byte result
            b[i] = @truncate(bv ^ difference); // safe: byte result
        }
    }
    pub fn format(_: Choice, _: *std.Io.Writer) std.Io.Writer.Error!void {
        @compileError("ChoiceNotFormattable: explicitly declassify a completed verdict");
    }
};
pub const OrderChoices = struct { lt: Choice, eq: Choice, gt: Choice };
pub const CompareError = error{LengthMismatch};
pub const SelectError = error{PartialOverlap};

pub inline fn equal(comptime N: usize, a: *const [N]u8, b: *const [N]u8) Choice {
    return equalKernel(a, b);
}
/// Lengths and addresses are public. Every byte of the common length is read.
pub inline fn equalBytes(a: []const u8, b: []const u8) CompareError!Choice {
    @setRuntimeSafety(true);
    if (a.len != b.len) return error.LengthMismatch;
    return equalKernel(a, b);
}
inline fn equalKernel(a: []const u8, b: []const u8) Choice {
    @setRuntimeSafety(true);
    const x: []const volatile u8 = a;
    const y: []const volatile u8 = b;
    var difference: u32 = 0;
    for (x, y) |xi, yi| difference |= @as(u32, xi ^ yi);
    // difference is 0..255; wrapping subtract has high byte set only at zero.
    return fromKernel(((barrier(u32, difference) -% 1) >> 8) & 1);
}
/// Endian is PUBLIC. The first unequal most-significant byte determines order.
pub inline fn compareUnsigned(comptime N: usize, endian: std.lang.Endian, a: *const [N]u8, b: *const [N]u8) OrderChoices {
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
    return .{ .lt = fromKernel(lt), .eq = fromKernel(eq), .gt = fromKernel(gt) };
}
/// The register-wide words an integer kernel works on: one, or two for 128 bits.
fn Word(comptime T: type) type {
    if (@typeInfo(T) != .int) @compileError("a secret integer kernel requires a fixed-width integer, not " ++ @typeName(T));
    return switch (@typeInfo(T).int.bits) {
        8, 16, 32 => u32,
        64, 128 => u64,
        else => @compileError("a secret integer kernel takes 8/16/32/64/128-bit integers, not " ++ @typeName(T)),
    };
}
/// `value`'s words, the least significant first. `ordered` turns a signed integer's sign bit over, so its
/// order is that of the words as unsigned.
inline fn split(comptime T: type, value: T, comptime ordered: bool) [if (@bitSizeOf(T) == 128) 2 else 1]Word(T) {
    const bits = @typeInfo(T).int.bits;
    const Bits = @Int(.unsigned, bits);
    const sign: Bits = if (ordered and @typeInfo(T).int.signedness == .signed) 1 << (bits - 1) else 0;
    const pattern = @as(Bits, @bitCast(value)) ^ sign; // safe: same-width representation, including signed integers
    if (comptime bits == 128) return .{ @truncate(pattern), @truncate(pattern >> 64) }; // safe: each keeps its own half
    return .{pattern};
}
/// One when `x` is zero: neither it nor its negation then has the top bit. The bit passes a barrier, here and
/// in `borrow`, so what combines two of them combines registers and never two comparisons, which the
/// optimizer may turn into a choice on one of them.
inline fn isZero(comptime W: type, x: W) u32 {
    const seen = barrier(W, x);
    return barrier(u32, @truncate((seen | (0 -% seen)) >> (@bitSizeOf(W) - 1))) ^ 1; // safe: one bit is left
}
/// One when `x` is below `y`: the borrow of `x - y`, from the top bits alone.
inline fn borrow(comptime W: type, x: W, y: W) u32 {
    const a = barrier(W, x);
    const b = barrier(W, y);
    return barrier(u32, @truncate(((~a & b) | (~(a ^ b) & (a -% b))) >> (@bitSizeOf(W) - 1))); // safe: one bit is left
}
/// Whether two integers of 8, 16, 32, 64 or 128 bits, signed or not, are equal.
pub inline fn equalInt(comptime T: type, a: T, b: T) Choice {
    const x = split(T, a, false);
    const y = split(T, b, false);
    var difference: Word(T) = 0;
    inline for (x, y) |xi, yi| difference |= xi ^ yi;
    return fromKernel(isZero(Word(T), difference));
}
/// The order of two integers of the widths `equalInt` takes, signed ones by their sign: exactly one of the
/// three choices is one.
pub inline fn compareInt(comptime T: type, a: T, b: T) OrderChoices {
    const x = split(T, a, true);
    const y = split(T, b, true);
    var eq: u32 = 1;
    var lt: u32 = 0;
    var gt: u32 = 0;
    comptime var i = x.len;
    inline while (i != 0) {
        i -= 1; // the most significant word first
        lt |= borrow(Word(T), x[i], y[i]) & eq;
        gt |= borrow(Word(T), y[i], x[i]) & eq;
        eq &= isZero(Word(T), x[i] ^ y[i]);
    }
    return .{ .lt = fromKernel(lt), .eq = fromKernel(eq), .gt = fromKernel(gt) };
}
inline fn fromKernel(bit: u32) Choice {
    return .{ .aegis_bit = @truncate(barrier(u32, bit)) }; // safe: kernels establish 0/1; truncation never branches
}
const barrier = registers.barrier;
inline fn partialOverlap(comptime N: usize, out: *[N]u8, source: *const [N]u8) bool {
    const d = @intFromPtr(out); // safe: live address used only for public extent validation
    const s = @intFromPtr(source); // safe: live address used only for public extent validation
    if (d == s or N == 0) return false;
    // Ordered subtraction avoids address-end overflow, even at the top of usize.
    return if (d > s) d - s < N else s - d < N;
}
/// The Zig releases `zig build check-choices` inspected, each with its own compiles. A release joins
/// the list once check-choices has passed on it and hosted CI runs the check with it.
const audited_zigs = [_][]const u8{"0.17.1"};

fn auditedBuild() bool {
    for (audited_zigs) |zig| {
        if (std.mem.eql(u8, builtin.zig_version_string, zig)) break;
    } else return false;
    if (builtin.zig_backend != .stage2_llvm) return false;
    if (std.options.side_channels_mitigations == .none) return false;
    @setEvalBranchQuota(100_000);
    for (profiles.all) |profile| {
        const query = std.Target.Query.parse(.{ .arch_os_abi = profile.target, .cpu_features = profile.cpu }) catch assert.never("every listed profile parses; a test parses each one");
        const arch = query.cpu_arch.?;
        const os = query.os_tag.?;
        if (builtin.target.cpu.arch != arch or builtin.target.os.tag != os) continue;
        if (query.abi) |abi| if (builtin.target.abi != abi) continue;
        var cpu = switch (query.cpu_model) {
            .baseline => std.Target.Cpu.baseline(arch, builtin.target.os),
            .explicit => |model| model.toCpu(arch),
            // unreachable: a listed CPU is "baseline" or a model name.
            else => unreachable,
        };
        // Zig 0.17.1 compiles for every Apple model without `fuse_aes`, whatever `-mcpu` says
        // (std.zig.system, Zig issue 37215).
        if (arch == .aarch64 and os == .macos) cpu.features.removeFeature(@backingInt(std.Target.aarch64.Feature.fuse_aes));
        if (std.mem.eql(u8, builtin.target.cpu.model.name, cpu.model.name) and builtin.target.cpu.features.eql(cpu.features)) return true;
    }
    return false;
}
