//! The creator's record of one scope: a generation that moves on when the scope ends.
const builtin = @import("builtin");
const std = @import("std");
const Atomic = @import("../Atomic.zig").Atomic;

/// Scope checks follow Zig's runtime safety: on in Debug and ReleaseSafe, absent from ReleaseFast and ReleaseSmall.
pub const checked = builtin.optimize == .debug or builtin.optimize == .safe;

/// Which of a slot's scopes this is, counted up as each ends.
pub const Generation = enum(u64) {
    first = 1,
    /// One past the last usable generation. A slot that reaches it never opens a scope again.
    retired = std.math.maxInt(u64),
    _,

    pub inline fn next(generation: Generation) Generation {
        return @fromBackingInt(@backingInt(generation) + 1);
    }
};

/// A generation read and written without tearing where the target has 64-bit atomics, and as a plain
/// integer on narrower targets, which have no 64-bit atomics to give. There a check racing the end of its
/// scope can read half an update and call a live reference expired, never an expired one live.
const Cell = if (@bitSizeOf(usize) >= 64) Atomic(Generation) else Plain;

/// The narrow-target generation, with the atomic one's operations.
pub const Plain = struct {
    raw: Generation,
    pub fn init(value: Generation) Plain {
        return .{ .raw = value };
    }
    pub fn load(self: *const Plain, _: std.lang.AtomicOrder) Generation {
        return self.raw;
    }
    pub fn store(self: *Plain, value: Generation, _: std.lang.AtomicOrder) void {
        self.raw = value;
    }
};

/// Where a scope's generation lives. The creator's table owns the slots, never the scope's own memory,
/// so a check made after the scope ended still reads live metadata. Zero-sized outside Debug and ReleaseSafe.
pub const Slot = if (checked) struct {
    /// Private: the generation the open scope holds, and the next one once it ended.
    generation: Cell = .init(.first),
    /// Private: the next free slot while this one is free.
    next: usize = std.math.maxInt(usize),
} else struct {};
