//! Paired exports for the reader-writer spin guard, the timing span and the stack scrub;
//! check-parity compares them.
const std = @import("std");
const a = @import("aegis");
const c = @import("spin_rw_timing.zig");
comptime {
    std.debug.assert(@sizeOf(a.SpinRwGuarded(u64)) == @sizeOf(c.DirectSpinRw));
    std.debug.assert(@alignOf(a.SpinRwGuarded(u64)) == @alignOf(c.DirectSpinRw));
    std.debug.assert(@sizeOf(a.SpinRwGuarded(u64).ReadGuard) == @sizeOf(*c.DirectSpinRw));
    std.debug.assert(@sizeOf(a.SpinRwGuarded(u64).WriteGuard) == @sizeOf(*c.DirectSpinRw));
}
export fn baselineSpinRwRead(owner: *c.DirectSpinRw) u64 {
    return c.spinRead(false, owner);
}
export fn wrapperSpinRwRead(owner: *a.SpinRwGuarded(u64)) u64 {
    return c.spinRead(true, owner);
}
export fn baselineSpinRwWrite(owner: *c.DirectSpinRw, value: u64) void {
    c.spinWrite(false, owner, value);
}
export fn wrapperSpinRwWrite(owner: *a.SpinRwGuarded(u64), value: u64) void {
    c.spinWrite(true, owner, value);
}
export fn baselineTimingSpan(value: *const [32]u8) u8 {
    return c.timingSpan(false, value);
}
export fn wrapperTimingSpan(value: *const [32]u8) u8 {
    return c.timingSpan(true, value);
}
export fn baselineScrubStack() void {
    c.scrub(false);
}
export fn wrapperScrubStack() void {
    c.scrub(true);
}
