//! Paired exports for the guards, the bounded containers and the owner; check-parity compares them.
const std = @import("std");
const a = @import("aegis");
const c = @import("guarded_bounded.zig");
export fn baselineGuardedBoundedMutex(io: *const std.Io, owner: *c.DirectMutex) u64 {
    return c.mutex(false, io.*, owner) catch |err| @intFromError(err);
}
export fn wrapperGuardedBoundedMutex(io: *const std.Io, owner: *a.BlockingGuarded(u64)) u64 {
    return c.mutex(true, io.*, owner) catch |err| @intFromError(err);
}
export fn baselineGuardedBoundedRwRead(io: *const std.Io, owner: *c.DirectRw) u64 {
    return c.rw(false, false, io.*, owner) catch |err| @intFromError(err);
}
export fn wrapperGuardedBoundedRwRead(io: *const std.Io, owner: *a.RwGuarded(u64)) u64 {
    return c.rw(true, false, io.*, owner) catch |err| @intFromError(err);
}
export fn baselineGuardedBoundedRwWrite(io: *const std.Io, owner: *c.DirectRw) u64 {
    return c.rw(false, true, io.*, owner) catch |err| @intFromError(err);
}
export fn wrapperGuardedBoundedRwWrite(io: *const std.Io, owner: *a.RwGuarded(u64)) u64 {
    return c.rw(true, true, io.*, owner) catch |err| @intFromError(err);
}
export fn baselineGuardedBoundedOnceReady(owner: *c.DirectOnce) ?*const u64 {
    return c.onceReady(false, owner);
}
export fn wrapperGuardedBoundedOnceReady(owner: *a.Once(u64)) ?*const u64 {
    return c.onceReady(true, owner);
}
export fn baselineGuardedBoundedOnceCold(io: *const std.Io, owner: *c.DirectOnce, seed: u64) ?*const u64 {
    return c.onceCold(false, io.*, owner, seed) catch null;
}
export fn wrapperGuardedBoundedOnceCold(io: *const std.Io, owner: *a.Once(u64), seed: u64) ?*const u64 {
    return c.onceCold(true, io.*, owner, seed) catch null;
}
export fn baselineGuardedBoundedCondition(io: *const std.Io, changed: *c.DirectCondition, owner: *c.DirectMutex, timeout: *const std.Io.Timeout) u64 {
    return c.condition(false, io.*, changed, owner, timeout.*) catch |err| @intFromError(err);
}
export fn wrapperGuardedBoundedCondition(io: *const std.Io, changed: *a.Condition, owner: *a.BlockingGuarded(u64), timeout: *const std.Io.Timeout) u64 {
    return c.condition(true, io.*, changed, owner, timeout.*) catch |err| @intFromError(err);
}
export fn baselineGuardedBoundedArray(owner: *c.DirectArray, input: u64) bool {
    return c.array(false, owner, input);
}
export fn wrapperGuardedBoundedArray(owner: *a.bounded.Array(u64, 3), input: u64) bool {
    return c.array(true, owner, input);
}
export fn baselineGuardedBoundedQueue(owner: *c.DirectQueue, input: u64) bool {
    return c.queue(false, owner, input);
}
export fn wrapperGuardedBoundedQueue(owner: *a.bounded.Ring(u64, 3), input: u64) bool {
    return c.queue(true, owner, input);
}
export fn baselineGuardedBoundedBuffer(owner: *c.DirectBuffer, input: u64) bool {
    return c.buffer(false, owner, input);
}
export fn wrapperGuardedBoundedBuffer(owner: *a.bounded.Buffer(u64), input: u64) bool {
    return c.buffer(true, owner, input);
}
export fn baselineGuardedBoundedBudget(owner: *c.DirectBudget, amount: u64, release: u64) bool {
    return c.budget(false, owner, amount, release);
}
export fn wrapperGuardedBoundedBudget(owner: *a.bounded.Budget(u64), amount: u64, release: u64) bool {
    return c.budget(true, owner, amount, release);
}
export fn baselineGuardedBoundedOwned(owner: *c.DirectOwned, fail: bool) void {
    return c.owned(false, owner, fail);
}
export fn wrapperGuardedBoundedOwned(owner: *c.Owned, fail: bool) void {
    return c.owned(true, owner, fail);
}
export fn baselineGuardedBoundedConfined(owner: *c.DirectConfined, identity: a.TaskIdentity) u64 {
    return c.confined(false, owner, identity);
}
export fn wrapperGuardedBoundedConfined(owner: *a.Confined(u64), identity: a.TaskIdentity) u64 {
    return c.confined(true, owner, identity);
}
export fn baselineGuardedBoundedOrdered(io: *const std.Io, owner: *c.DirectMutex) u64 {
    return c.ordered(false, io.*, owner) catch |err| @intFromError(err);
}
export fn wrapperGuardedBoundedOrdered(io: *const std.Io, owner: *c.Ordered) u64 {
    return c.ordered(true, io.*, owner) catch |err| @intFromError(err);
}
comptime {
    std.debug.assert(@sizeOf(c.DirectMutex) == @sizeOf(a.BlockingGuarded(u64)));
    std.debug.assert(@alignOf(c.DirectMutex) == @alignOf(a.BlockingGuarded(u64)));
    std.debug.assert(@sizeOf(c.DirectRw) == @sizeOf(a.RwGuarded(u64)));
    std.debug.assert(@alignOf(c.DirectRw) == @alignOf(a.RwGuarded(u64)));
    std.debug.assert(@sizeOf(c.DirectRw) == @sizeOf(a.RwGuarded(u64)));
    std.debug.assert(@alignOf(c.DirectRw) == @alignOf(a.RwGuarded(u64)));
    std.debug.assert(@sizeOf(c.DirectOnce) == @sizeOf(a.Once(u64)));
    std.debug.assert(@alignOf(c.DirectOnce) == @alignOf(a.Once(u64)));
    std.debug.assert(@sizeOf(c.DirectOnce) == @sizeOf(a.Once(u64)));
    std.debug.assert(@alignOf(c.DirectOnce) == @alignOf(a.Once(u64)));
    std.debug.assert(@sizeOf(c.DirectMutex) == @sizeOf(a.BlockingGuarded(u64)));
    std.debug.assert(@alignOf(c.DirectMutex) == @alignOf(a.BlockingGuarded(u64)));
    std.debug.assert(@sizeOf(c.DirectArray) == @sizeOf(a.bounded.Array(u64, 3)));
    std.debug.assert(@alignOf(c.DirectArray) == @alignOf(a.bounded.Array(u64, 3)));
    std.debug.assert(@sizeOf(c.DirectQueue) == @sizeOf(a.bounded.Ring(u64, 3)));
    std.debug.assert(@alignOf(c.DirectQueue) == @alignOf(a.bounded.Ring(u64, 3)));
    std.debug.assert(@sizeOf(c.DirectBuffer) == @sizeOf(a.bounded.Buffer(u64)));
    std.debug.assert(@alignOf(c.DirectBuffer) == @alignOf(a.bounded.Buffer(u64)));
    std.debug.assert(@sizeOf(c.DirectBudget) == @sizeOf(a.bounded.Budget(u64)));
    std.debug.assert(@alignOf(c.DirectBudget) == @alignOf(a.bounded.Budget(u64)));
    std.debug.assert(@sizeOf(c.DirectOwned) == @sizeOf(c.Owned));
    std.debug.assert(@alignOf(c.DirectOwned) == @alignOf(c.Owned));
    std.debug.assert(@sizeOf(c.DirectConfined) == @sizeOf(a.Confined(u64)));
    std.debug.assert(@alignOf(c.DirectConfined) == @alignOf(a.Confined(u64)));
    std.debug.assert(@sizeOf(c.DirectMutex) == @sizeOf(c.Ordered));
    std.debug.assert(@alignOf(c.DirectMutex) == @alignOf(c.Ordered));
    std.debug.assert(@sizeOf(a.BlockingGuarded(u64).Guard) == @sizeOf(*u64));
    std.debug.assert(@sizeOf(a.RwGuarded(u64).ReadGuard) == @sizeOf(*u64));
    std.debug.assert(@sizeOf(a.RwGuarded(u64).WriteGuard) == @sizeOf(*u64));
}

export fn baselineGuardedBoundedRingBuffer(owner: *c.DirectRingBuffer, input: u64) bool {
    return c.ringBuffer(false, owner, input);
}
export fn wrapperGuardedBoundedRingBuffer(owner: *a.bounded.RingBuffer(u64), input: u64) bool {
    return c.ringBuffer(true, owner, input);
}
export fn baselineGuardedBoundedLimit(maximum: u64, amount: u64) bool {
    return c.limit(false, maximum, amount);
}
export fn wrapperGuardedBoundedLimit(maximum: u64, amount: u64) bool {
    return c.limit(true, maximum, amount);
}
comptime {
    std.debug.assert(@sizeOf(c.DirectRingBuffer) == @sizeOf(a.bounded.RingBuffer(u64)));
    std.debug.assert(@alignOf(c.DirectRingBuffer) == @alignOf(a.bounded.RingBuffer(u64)));
}
