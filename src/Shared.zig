//! Counted shared ownership of one allocated value.
const std = @import("std");
const builtin = @import("builtin");
const interior = @import("interior.zig");
const move = @import("move.zig");
const diagnostics = builtin.optimize == .debug;

/// One allocated `T` and an atomic count of the handles that own it; the last `release` runs `cleanup`
/// once and frees the block, and a last `releaseInto` hands the value to its caller instead. Cleanup is
/// static, infallible and nonblocking, and runs on whichever task releases last. A handle is one pointer:
/// each handle is given up once, and a copy made with `=` instead of `retain` is a caller bug (Debug
/// diagnoses a handle given up twice). A `T` that declares `pub const interior_lock = true` is handed out
/// mutable; any other is const.
pub fn Shared(comptime T: type, comptime cleanup: fn (*T) void) type {
    return Counted(T, false, cleanup);
}

/// `Shared` for a value released through `Io`, such as one that holds an open file: the last
/// `release(io)` runs `cleanup(&value, io)`. The block stores no `Io`; the task that releases last
/// passes its own, as `own.OwnedIo` does. Cleanup is still static, infallible and run once, so a
/// close that can fail belongs in an explicit finish first. Everything else is `Shared`'s.
pub fn SharedIo(comptime T: type, comptime cleanup: fn (*T, std.Io) void) type {
    return Counted(T, true, cleanup);
}

fn Counted(comptime T: type, comptime with_io: bool, comptime cleanup: if (with_io) fn (*T, std.Io) void else fn (*T) void) type {
    return struct {
        const Self = @This();
        const Block = struct {
            /// Private: handles that own the value; zero only while being freed.
            count: std.atomic.Value(usize) = .init(1),
            /// Private: the allocator the block came from, kept to free it.
            gpa: std.mem.Allocator,
            /// Private: the value, alive while any handle is.
            data: T,
        };
        /// The pointer handed out: mutable only for a type that locks itself.
        pub const Ref = interior.Handout(T);
        /// Past this many handles `retain` fails stop: the count is a resource limit, never wrapped.
        pub const maximum_handles = std.math.maxInt(usize) / 2;
        /// Private: the shared block, stable until the last handle is released.
        aegis_block: *Block,
        /// Private: Debug-only exactly-once witness for this handle value.
        aegis_live: if (diagnostics) bool else void = if (diagnostics) true else {},

        /// A new block holding `value`, with one handle.
        pub fn create(gpa: std.mem.Allocator, value: T) std.mem.Allocator.Error!Self {
            const block = try gpa.create(Block);
            block.* = .{ .gpa = gpa, .data = value };
            return .{ .aegis_block = block };
        }

        /// A new block that takes the payload from `source` by `moveInto` when `T` declares it, else by
        /// assignment. On an allocation error `source` is untouched; on success it is consumed.
        pub fn createFrom(gpa: std.mem.Allocator, source: *T) std.mem.Allocator.Error!Self {
            const block = try gpa.create(Block);
            block.gpa = gpa;
            block.count = .init(1);
            move.into(T, source, &block.data);
            return .{ .aegis_block = block };
        }

        /// What `createInPlace` fails with: `init_fn`'s errors, or the block's allocation. An `init_fn`
        /// that cannot fail adds none.
        pub fn CreateInPlaceError(comptime init_fn: anytype) type {
            const Return = @typeInfo(@TypeOf(init_fn)).@"fn".return_type.?;
            return switch (@typeInfo(Return)) {
                .error_union => |info| info.error_set || std.mem.Allocator.Error,
                else => std.mem.Allocator.Error,
            };
        }

        /// A new block whose value `init_fn(context, &value)` builds in place, before any handle
        /// exists, so a value that must not be copied (key material) is never anywhere but in the
        /// block. On `init_fn`'s error the whole block is erased and then freed, without `cleanup`,
        /// since the value was never whole: what a half-run `init_fn` wrote there is gone with it.
        /// Releasing what `init_fn` itself acquired before it failed is `init_fn`'s own (its
        /// `errdefer`).
        pub fn createInPlace(gpa: std.mem.Allocator, context: anytype, comptime init_fn: anytype) CreateInPlaceError(init_fn)!Self {
            const block = try gpa.create(Block);
            block.gpa = gpa;
            block.count = .init(1);
            const Return = @typeInfo(@TypeOf(init_fn)).@"fn".return_type.?;
            if (comptime @typeInfo(Return) != .error_union) {
                init_fn(context, &block.data);
                return .{ .aegis_block = block };
            }
            init_fn(context, &block.data) catch |err| {
                const bytes = std.mem.asBytes(block);
                std.crypto.secureZero(u8, bytes);
                // Allocator.destroy poisons the block in Debug before the free: free its exact
                // extent directly, so the allocator sees the erased bytes.
                gpa.rawFree(bytes, .of(Block), @returnAddress());
                return err;
            };
            return .{ .aegis_block = block };
        }

        /// Another handle to the same value. Release both.
        pub fn retain(self: *const Self) Self {
            if (diagnostics) std.debug.assert(self.aegis_live);
            const before = self.aegis_block.count.fetchAdd(1, .monotonic);
            if (before >= maximum_handles) @panic("shared owner handle count overflow");
            return .{ .aegis_block = self.aegis_block };
        }

        /// The value, for as long as this handle is held.
        pub fn get(self: *const Self) Ref {
            if (diagnostics) std.debug.assert(self.aegis_live);
            return &self.aegis_block.data;
        }

        /// Gives this handle up; the last one runs cleanup and frees the block. The handle is consumed.
        /// `SharedIo`'s takes the `Io` its cleanup runs on: `release(io)`.
        pub const release = if (with_io) releaseIo else releasePlain;

        fn releasePlain(self: *Self) void {
            const block = self.last() orelse return;
            cleanup(&block.data);
            const gpa = block.gpa;
            gpa.destroy(block);
        }

        fn releaseIo(self: *Self, io: std.Io) void {
            const block = self.last() orelse return;
            cleanup(&block.data, io);
            const gpa = block.gpa;
            gpa.destroy(block);
        }

        /// Gives this handle up. The last one moves the payload to `out`, frees the block, runs no cleanup
        /// and returns true: the payload is the caller's now. Otherwise false, and `out` is untouched. The
        /// handle is consumed either way. The payload moves by its `moveInto` when `T` declares it, else by
        /// assignment, which leaves its bytes in the freed block: a payload that must not stay there declares
        /// `moveInto`. A last handle given up by `release` runs the cleanup, so where one holder must end
        /// with the payload every holder calls this.
        pub fn releaseInto(self: *Self, out: *T) bool {
            const block = self.last() orelse return false;
            move.into(T, &block.data, out);
            const gpa = block.gpa;
            gpa.destroy(block);
            return true;
        }

        /// Consumes this handle: the block when it was the last, which the caller empties and frees.
        inline fn last(self: *Self) ?*Block {
            if (diagnostics) {
                std.debug.assert(self.aegis_live);
                self.aegis_live = false;
            }
            const block = self.aegis_block;
            if (block.count.fetchSub(1, .release) != 1) return null;
            // Acquire what every earlier release published before the value is cleaned or moved out.
            _ = block.count.load(.acquire);
            return block;
        }
    };
}

/// `Shared` with weak handles: a `Weak` names the value without keeping it alive, and gives a handle to it
/// for as long as one is held elsewhere. For a cache's entry or a child's link to its parent, which as a
/// `Shared` would keep each other alive for good.
///
/// It is a type of its own because the block holds a second count: the last `release` cleans the value, and
/// the block's memory goes back once the last weak handle has gone too. Everything else is `Shared`'s.
pub fn SharedWeak(comptime T: type, comptime cleanup: fn (*T) void) type {
    return Watched(T, false, cleanup);
}

/// `SharedWeak` for a value released through `Io`: the last `release(io)` runs `cleanup(&value, io)`, as
/// `SharedIo`'s does. A weak handle takes no `Io`, since giving it up cleans nothing.
pub fn SharedWeakIo(comptime T: type, comptime cleanup: fn (*T, std.Io) void) type {
    return Watched(T, true, cleanup);
}

fn Watched(comptime T: type, comptime with_io: bool, comptime cleanup: if (with_io) fn (*T, std.Io) void else fn (*T) void) type {
    return struct {
        const Self = @This();
        const Cell = struct {
            /// Private: handles that own the value; once zero, never raised again.
            count: std.atomic.Value(usize) = .init(1),
            /// Private: the value, alive while `count` is above zero.
            data: T,
        };
        /// The block, counted by the weak handles and by the owning ones as one: the last of those cleans the
        /// value and then gives that one up, so the cell outlives every look at `count`.
        const Memory = Counted(Cell, false, untouched);
        fn untouched(_: *Cell) void {}

        /// The pointer handed out: mutable only for a type that locks itself.
        pub const Ref = interior.Handout(T);
        /// Past this many handles `retain` and `upgrade` fail stop: the count is never wrapped.
        pub const maximum_handles = Memory.maximum_handles;
        /// Private: the block. Every owning handle holds this same one, and only the last releases it.
        aegis_memory: Memory,
        /// Private: Debug-only exactly-once witness for this handle value.
        aegis_live: if (diagnostics) bool else void = if (diagnostics) true else {},

        /// A new block holding `value`, with one handle and no weak one.
        pub fn create(gpa: std.mem.Allocator, value: T) std.mem.Allocator.Error!Self {
            return .{ .aegis_memory = try Memory.create(gpa, .{ .data = value }) };
        }
        /// A new block that takes the payload from `source`, as `Shared.createFrom` does.
        pub fn createFrom(gpa: std.mem.Allocator, source: *T) std.mem.Allocator.Error!Self {
            return createInPlace(gpa, source, struct {
                fn take(from: *T, data: *T) void {
                    move.into(T, from, data);
                }
            }.take);
        }
        /// What `createInPlace` fails with: `init_fn`'s errors, or the block's allocation.
        pub fn CreateInPlaceError(comptime init_fn: anytype) type {
            return Memory.CreateInPlaceError(init_fn);
        }
        /// A new block whose value `init_fn(context, &value)` builds in place, with `Shared.createInPlace`'s
        /// promises: on its error the block is erased and freed, without `cleanup`.
        pub fn createInPlace(gpa: std.mem.Allocator, context: anytype, comptime init_fn: anytype) CreateInPlaceError(init_fn)!Self {
            const Return = @typeInfo(@TypeOf(init_fn)).@"fn".return_type.?;
            // The type init_fn names, so a literal context takes it here as in a direct call.
            const Context = @typeInfo(@TypeOf(init_fn)).@"fn".param_types[0] orelse @TypeOf(context);
            const memory = try Memory.createInPlace(gpa, context, struct {
                fn build(given: Context, cell: *Cell) Return {
                    cell.count = .init(1);
                    return init_fn(given, &cell.data);
                }
            }.build);
            return .{ .aegis_memory = memory };
        }

        fn cellOf(memory: *const Memory) *Cell {
            return &memory.aegis_block.data;
        }

        /// Another handle to the same value. Release both.
        pub fn retain(self: *const Self) Self {
            if (diagnostics) std.debug.assert(self.aegis_live);
            const before = cellOf(&self.aegis_memory).count.fetchAdd(1, .monotonic);
            if (before >= maximum_handles) @panic("shared owner handle count overflow");
            return .{ .aegis_memory = self.aegis_memory };
        }
        /// The value, for as long as this handle is held.
        pub fn get(self: *const Self) Ref {
            if (diagnostics) std.debug.assert(self.aegis_live);
            return &cellOf(&self.aegis_memory).data;
        }
        /// A weak handle to the value. This one stays held.
        pub fn downgrade(self: *const Self) Weak {
            if (diagnostics) std.debug.assert(self.aegis_live);
            return .{ .aegis_memory = self.aegis_memory.retain() };
        }

        /// Gives this handle up; the last one runs cleanup, after which no weak handle gives one again.
        /// `SharedWeakIo`'s takes the `Io` its cleanup runs on: `release(io)`.
        pub const release = if (with_io) releaseIo else releasePlain;
        fn releasePlain(self: *Self) void {
            var memory = self.last() orelse return;
            cleanup(&cellOf(&memory).data);
            memory.release();
        }
        fn releaseIo(self: *Self, io: std.Io) void {
            var memory = self.last() orelse return;
            cleanup(&cellOf(&memory).data, io);
            memory.release();
        }
        /// Gives this handle up as `Shared.releaseInto` does: the last one moves the payload to `out`, runs no
        /// cleanup and returns true. A payload moved by assignment leaves its bytes in the block, which here
        /// stays until the last weak handle goes.
        pub fn releaseInto(self: *Self, out: *T) bool {
            var memory = self.last() orelse return false;
            move.into(T, &cellOf(&memory).data, out);
            memory.release();
            return true;
        }
        /// Consumes this handle: the block when it was the last, whose caller ends the value and then
        /// releases the block.
        inline fn last(self: *Self) ?Memory {
            if (diagnostics) {
                std.debug.assert(self.aegis_live);
                self.aegis_live = false;
            }
            const memory = self.aegis_memory;
            const count = &cellOf(&memory).count;
            if (count.fetchSub(1, .release) != 1) return null;
            // Acquire what every earlier release published before the value is cleaned or moved out.
            _ = count.load(.acquire);
            return memory;
        }

        /// Names the value and keeps only its memory. Given up once, by `release`.
        pub const Weak = struct {
            /// Private: one count of the block.
            aegis_memory: Memory,

            /// A handle to the value, or null once the last one was given up. Release it like any other. A
            /// value being cleaned is never handed out.
            pub fn upgrade(self: *const Weak) ?Self {
                if (diagnostics) std.debug.assert(self.aegis_memory.aegis_live);
                const memory = self.aegis_memory;
                const count = &cellOf(&memory).count;
                var seen = count.load(.monotonic);
                while (seen != 0) {
                    if (seen >= maximum_handles) @panic("shared owner handle count overflow");
                    seen = count.cmpxchgWeak(seen, seen + 1, .acquire, .monotonic) orelse return .{ .aegis_memory = memory };
                }
                return null;
            }
            /// Another weak handle. Release both.
            pub fn retain(self: *const Weak) Weak {
                return .{ .aegis_memory = self.aegis_memory.retain() };
            }
            /// Gives this weak handle up. The value is not touched; the block's memory goes back with the last
            /// handle of either kind.
            pub fn release(self: *Weak) void {
                self.aegis_memory.release();
            }
        };
    };
}
