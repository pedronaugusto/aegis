//! The list that grows by itself, in steps and up to its maximum, and the buffer that takes a slice or a text
//! into the room it has: neither changed by what it refuses.
const std = @import("std");
const shake = @import("shakedown");
const a = @import("../root.zig");
const b = a.bounded;
const own = a.own;
const t = std.testing;

fn drop(_: *u8) void {}
fn forget(_: *u64) void {}

/// What a list or a buffer holds and where, to compare after a refusal.
fn Before(comptime T: type) type {
    return struct {
        storage: []const T,
        copy: []T,
        fn of(buffer: *b.Buffer(T)) !@This() {
            return .{ .storage = buffer.aegis_storage, .copy = try t.allocator.dupe(T, buffer.items()) };
        }
        /// The same entries, in the same storage: borrows taken before the refusal still hold.
        fn expectKept(self: @This(), buffer: *b.Buffer(T)) !void {
            defer t.allocator.free(self.copy);
            try t.expectEqual(self.storage.ptr, buffer.aegis_storage.ptr);
            try t.expectEqual(self.storage.len, buffer.capacity());
            try t.expectEqualSlices(T, self.copy, buffer.items());
        }
    };
}

/// Growing in place is always another place: the old memory is given back, whatever still points there.
const Elsewhere = struct {
    gpa: std.mem.Allocator,
    fn allocator(self: *Elsewhere) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = std.mem.Allocator.noResize, .remap = remap, .free = free } };
    }
    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *Elsewhere = @ptrCast(@alignCast(context));
        return self.gpa.rawAlloc(len, alignment, ret);
    }
    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        const fresh = alloc(context, len, alignment, ret) orelse return null;
        const kept = @min(memory.len, len);
        @memcpy(fresh[0..kept], memory[0..kept]);
        free(context, memory, alignment, ret);
        return fresh;
    }
    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const self: *Elsewhere = @ptrCast(@alignCast(context));
        @memset(memory, 0xee);
        self.gpa.rawFree(memory, alignment, ret);
    }
};

/// Refused with `expected`, and the list as it was.
fn expectRefused(comptime T: type, list: *b.List(T), expected: anyerror, context: anytype, comptime call: anytype) !void {
    const before: Before(T) = try .of(&list.aegis_buffer);
    const result = call(list, context);
    try before.expectKept(&list.aegis_buffer);
    try t.expectError(expected, result);
}

test "a growing list takes entries up to its maximum, and no further" {
    var list: b.List(u64) = .init(t.allocator, 1000);
    defer list.deinit(forget);
    try t.expectEqual(0, list.capacity());
    var moves: usize = 0;
    for (0..1000) |i| {
        const capacity = list.capacity();
        try t.expect(!list.isFull());
        if (i % 2 == 0) {
            try list.append(i);
        } else {
            var value: u64 = i;
            try list.appendFrom(&value);
        }
        if (list.capacity() != capacity) moves += 1;
        try t.expect(list.capacity() <= 1000);
    }
    // In steps that grow with it: a thousand appends are far from a thousand allocations.
    try t.expect(moves > 1 and moves < 16);
    try t.expect(list.isFull());
    try t.expectEqual(1000, list.len());
    for (list.constItems(), 0..) |value, i| try t.expectEqual(i, value);
    try expectRefused(u64, &list, error.Full, {}, struct {
        fn call(l: *b.List(u64), _: void) anyerror!void {
            return l.append(7);
        }
    }.call);
    try expectRefused(u64, &list, error.Full, {}, struct {
        fn call(l: *b.List(u64), _: void) anyerror!void {
            var value: u64 = 7;
            defer t.expectEqual(7, value) catch @panic("a refused value changed");
            return l.appendFrom(&value);
        }
    }.call);
    try expectRefused(u64, &list, error.Full, {}, struct {
        fn call(l: *b.List(u64), _: void) anyerror!void {
            return l.insert(3, 7);
        }
    }.call);
    try expectRefused(u64, &list, error.Full, {}, struct {
        fn call(l: *b.List(u64), _: void) anyerror!void {
            return l.reserveUnused(1);
        }
    }.call);
    try expectRefused(u64, &list, error.Full, {}, struct {
        fn call(l: *b.List(u64), _: void) anyerror!void {
            return l.reserve(1001);
        }
    }.call);
}

test "a growing list reserves what it is told, or a step ahead" {
    var list: b.List(u32) = .init(t.allocator, 500);
    defer list.deinit(struct {
        fn none(_: *u32) void {}
    }.none);
    try list.reserve(7);
    try t.expectEqual(7, list.capacity());
    try list.reserve(3);
    try t.expectEqual(7, list.capacity());
    try list.reserveUnused(7);
    try t.expectEqual(7, list.capacity());
    try list.reserveUnused(8);
    try t.expect(list.capacity() > 8);
    const storage = list.aegis_buffer.aegis_storage.ptr;
    for (0..8) |i| try list.append(@intCast(i));
    try t.expectEqual(storage, list.aegis_buffer.aegis_storage.ptr);
    try list.reserve(500);
    try t.expectEqual(500, list.capacity());
    // A maximum past what memory can address is refused by the allocator, not by a wrapped size.
    // The most entries whose bytes an address can count: no system has them, of 32 bits or 64. Half of
    // that is 2 GiB on 32 bits, which Linux grants.
    var broad: b.List([64]u8) = .init(t.allocator, std.math.maxInt(usize));
    defer broad.deinit(struct {
        fn none(_: *[64]u8) void {}
    }.none);
    try t.expectError(error.OutOfMemory, broad.reserve(std.math.maxInt(usize) / 64));
    try t.expectError(error.Full, broad.reserve(std.math.maxInt(usize) / 64 + 1));
    try t.expectError(error.Full, broad.reserveUnused(std.math.maxInt(usize)));
}

test "a growing list takes a slice whole or not at all" {
    var list: b.List(u8) = .init(t.allocator, 300);
    defer list.deinit(drop);
    try list.appendSlice("");
    try t.expectEqual(0, list.capacity());
    try list.appendSlice("abcd");
    const long: [297]u8 = @splat('x');
    try expectRefused(u8, &list, error.Full, @as([]const u8, &long), b.List(u8).appendSlice);
    try list.appendSlice(long[0..296]);
    try t.expectEqual(300, list.len());
    try t.expectEqualStrings("abcdxx", list.items()[0..6]);
    try t.expect(list.isFull());
    try list.appendSlice("");
    try expectRefused(u8, &list, error.Full, @as([]const u8, "y"), b.List(u8).appendSlice);
}

test "a growing list takes its own entries in again" {
    var elsewhere: Elsewhere = .{ .gpa = t.allocator };
    var list: b.List(u64) = .init(elsewhere.allocator(), 64);
    defer list.deinit(forget);
    try list.reserve(3);
    try list.appendSlice(&.{ 1, 2, 3 });
    try list.appendSlice(list.items()[1..]);
    try t.expectEqualSlices(u64, &.{ 1, 2, 3, 2, 3 }, list.items());
    while (list.len() < list.capacity()) try list.append(9);
    try list.append(list.items()[1]);
    try t.expectEqual(2, list.items()[list.len() - 1]);
    // Where they fit there is no move, and past the maximum no change.
    const used = list.len();
    try list.appendSlice(list.items()[0..2]);
    try t.expectEqualSlices(u64, &.{ 1, 2 }, list.items()[used..]);
    while (list.len() < 64) try list.append(9);
    try expectRefused(u64, &list, error.Full, @as([]const u64, list.items()[0..1]), b.List(u64).appendSlice);
}

/// Too wide for a register, so a call may pass it by where it lies.
const Wide = [512]u8;
fn leave(_: *Wide) void {}
fn wide(byte: u8) Wide {
    return @splat(byte);
}

test "a growing list copies an entry of its own before the storage moves" {
    var elsewhere: Elsewhere = .{ .gpa = t.allocator };
    var list: b.List(Wide) = .init(elsewhere.allocator(), 8);
    defer list.deinit(leave);
    try list.reserve(1);
    try list.append(wide('a'));
    try list.append(list.items()[0]);
    try t.expectEqualStrings(&wide('a'), &list.items()[1]);
    list.items()[1] = wide('b');
    try list.insert(0, list.items()[1]);
    for ("bab", list.items()) |byte, *entry| try t.expectEqualStrings(&wide(byte), entry);
}

test "insert takes one of the entries it moves, in an array and a buffer" {
    var array: b.Array(Wide, 4) = .init;
    var storage: [4]Wide = undefined;
    var buffer = b.Buffer(Wide).initBuffer(&storage);
    for ("ab") |byte| {
        try array.append(wide(byte));
        try buffer.append(wide(byte));
    }
    try array.insert(0, array.items()[1]);
    try buffer.insert(0, buffer.items()[1]);
    for ("bab", array.items(), buffer.items()) |byte, *in_array, *in_buffer| {
        try t.expectEqualStrings(&wide(byte), in_array);
        try t.expectEqualStrings(&wide(byte), in_buffer);
    }
}

test "a growing list inserts and removes as a buffer does" {
    var list: b.List(u32) = .init(t.allocator, 40);
    const none = struct {
        fn none(_: *u32) void {}
    }.none;
    defer list.deinit(none);
    for (0..20) |i| {
        try list.insert(0, @intCast(i));
        var value: u32 = @intCast(100 + i);
        try list.insertFrom(list.len(), &value);
    }
    for (list.items(), 0..) |value, i| try t.expectEqual(if (i < 20) 19 - i else 80 + i, value);
    try t.expectError(error.OutOfBounds, list.insert(41, 0));
    var value: u32 = 5;
    try t.expectError(error.OutOfBounds, list.insertFrom(41, &value));
    try t.expectError(error.Full, list.insertFrom(40, &value));
    try t.expectEqual(19, try list.remove(0));
    try t.expectEqual(18, try list.swapRemove(0));
    try t.expectEqual(119, (try list.at(0)).*);
    try list.removeInto(0, &value);
    try t.expectEqual(119, value);
    try list.swapRemoveInto(0, &value);
    try t.expectEqual(17, value);
    try t.expectEqual(118, (try list.at(0)).*);
    try list.popInto(&value);
    try t.expectEqual(117, value);
    try t.expectEqual(116, list.pop());
    try t.expectError(error.OutOfBounds, list.at(list.len()));
    try t.expectError(error.OutOfBounds, list.truncate(list.len() + 1, none));
    try list.truncate(1, none);
    try t.expectEqualSlices(u32, &.{118}, list.items());
    list.clear(none);
    try t.expectEqual(null, list.pop());
    try t.expectError(error.Empty, list.popInto(&value));
    try t.expectEqual(40, list.capacity());
}

/// Writes its bytes one at a time, so a refusal falls in the middle of the text.
const Slowly = struct {
    text: []const u8,
    /// Goes on after a refusal as if nothing had happened.
    careless: bool = false,
    pub fn format(self: Slowly, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (self.text) |byte| w.writeByte(byte) catch |err| if (!self.careless) return err;
    }
};

/// Prints a text longer than the room or the maximum leaves, by a formatter that stops at a refusal or goes on.
fn printLong(list: *b.List(u8), text: Slowly) anyerror!void {
    return list.print("{f}y", .{text});
}

test "a growing list takes a text whole or not at all" {
    var list: b.List(u8) = .init(t.allocator, 400);
    defer list.deinit(drop);
    try list.print("", .{});
    try t.expectEqual(0, list.capacity());
    try list.reserve(8);
    try list.print("{d}-{s}", .{ 12, "ab" });
    try list.print("{d}", .{123});
    try t.expectEqual(8, list.capacity());
    const long: [392]u8 = @splat('x');
    for ([_]bool{ false, true }) |careless| try expectRefused(u8, &list, error.Full, Slowly{ .text = &long, .careless = careless }, printLong);
    // Its own bytes are read from where they were until the whole text is there.
    try list.print("{s}|{d:0>5}|{f}|{s}", .{ list.items(), 7, Slowly{ .text = list.items() }, list.items() });
    try t.expectEqualStrings("12-ab12312-ab123|00007|12-ab123|12-ab123", list.items());
    try list.print("{f}", .{Slowly{ .text = long[0 .. 400 - list.len()] }});
    try t.expectEqual(400, list.len());
    try list.print("", .{});
    try expectRefused(u8, &list, error.Full, Slowly{ .text = "" }, printLong);
}

test "a buffer takes a slice or a text whole or not at all, and never grows" {
    var storage: [8]u8 = undefined;
    var over = b.Buffer(u8).initBuffer(&storage);
    defer over.deinit(drop);
    var allocated = try b.Buffer(u8).initAllocated(t.allocator, 8, 400);
    defer allocated.deinit(drop);
    for ([_]*b.Buffer(u8){ &over, &allocated }) |buffer| {
        try buffer.appendSlice("12");
        try buffer.print("{c}{s}", .{ '-', "ab" });
        try t.expectEqualStrings("12-ab", buffer.items());
        const before: Before(u8) = try .of(buffer);
        defer t.allocator.free(before.copy);
        try t.expectError(error.Full, buffer.appendSlice("1234"));
        try t.expectError(error.Full, buffer.print("{d}", .{1234}));
        for ([_]bool{ false, true }) |careless| {
            try t.expectError(error.Full, buffer.print("{f}", .{Slowly{ .text = "1234", .careless = careless }}));
        }
        const copy = try t.allocator.dupe(u8, before.copy);
        try (Before(u8){ .storage = before.storage, .copy = copy }).expectKept(buffer);
        try buffer.print("{s}", .{buffer.items()[0..2]});
        try buffer.appendSlice("3");
        try t.expectEqualStrings("12-ab123", buffer.items());
        try buffer.appendSlice("");
        try buffer.print("", .{});
        try t.expectError(error.Full, buffer.appendSlice("4"));
        try t.expectError(error.Full, buffer.print("4", .{}));
        try t.expectEqual(8, buffer.capacity());
    }
}

test "a growing list hands its entries on as the caller's slice, and is filled again" {
    var list: b.List(u8) = .init(t.allocator, 100);
    defer list.deinit(drop);
    const most: [100]u8 = @splat('m');
    for ([_][]const u8{ "", "abc", &most, "again" }) |text| {
        try list.appendSlice(text);
        const owned = try list.toOwnedSlice();
        defer t.allocator.free(owned);
        try t.expectEqualStrings(text, owned);
        try t.expectEqual(0, list.len());
        try t.expectEqual(0, list.capacity());
    }
    // Memory with nothing in it is given back too.
    try list.reserveUnused(10);
    t.allocator.free(try list.toOwnedSlice());
    try t.expectEqual(0, list.capacity());
    try list.appendSlice(&most);
    try t.expectError(error.Full, list.append('m'));
}

const Call = enum { one, text, from, slice, own, in, in_from, room, exact, owned };

/// Every call that takes memory in turn; what one refuses leaves the entries and the storage as they were.
fn growing(gpa: std.mem.Allocator) !void {
    var list: b.List(u8) = .init(gpa, 1 << 20);
    defer list.deinit(drop);
    for (std.enums.values(Call)) |call| {
        while (list.len() < list.capacity()) try list.append('.');
        const before: Before(u8) = try .of(&list.aegis_buffer);
        const long: [700]u8 = @splat('x');
        var value: u8 = 'v';
        const result: anyerror!void = switch (call) {
            .one => list.append('o'),
            // Longer than several steps: an allocation after the first fails halfway through the text.
            .text => list.print("{f}", .{Slowly{ .text = &long }}),
            .from => list.appendFrom(&value),
            .slice => list.appendSlice(&long),
            .own => list.appendSlice(list.items()),
            .in => list.insert(1, 'i'),
            .in_from => list.insertFrom(1, &value),
            .room => list.reserveUnused(1),
            .exact => list.reserve(list.capacity() + 1),
            .owned => if (list.pop()) |last| taken: {
                const owned = list.toOwnedSlice() catch |err| {
                    try list.append(last);
                    break :taken err;
                };
                gpa.free(owned);
            },
        };
        if (result) |_| {
            t.allocator.free(before.copy);
        } else |err| {
            try before.expectKept(&list.aegis_buffer);
            try t.expectEqual('v', value);
            return err;
        }
    }
}

test "a growing list is as it was after an allocation that fails halfway" {
    try t.checkAllAllocationFailures(t.allocator, growing, .{});
    var no_resize = shake.alloc.NoResize.init(t.allocator);
    try t.checkAllAllocationFailures(no_resize.allocator(), growing, .{});
}

const Resource = struct {
    gpa: std.mem.Allocator,
    bytes: []u8,
    fn deinit(self: *Resource) void {
        self.gpa.free(self.bytes);
        self.* = undefined;
    }
};

test "a growing list moves owners by their own move, and hands them on so" {
    const Owner = own.Owned(Resource, Resource.deinit);
    var elsewhere: Elsewhere = .{ .gpa = t.allocator };
    var list: b.List(Owner) = .init(elsewhere.allocator(), 20);
    defer list.deinit(Owner.deinit);
    for (0..20) |i| {
        var owner = Owner.init(.{ .gpa = t.allocator, .bytes = try t.allocator.alloc(u8, i + 1) });
        list.appendFrom(&owner) catch |err| {
            owner.deinit();
            return err;
        };
    }
    try list.truncate(19, Owner.deinit);
    for (0..2) |_| {
        const owners = try list.toOwnedSlice();
        defer elsewhere.allocator().free(owners);
        for (owners, 0..) |*owner, i| {
            try t.expectEqual(i + 1, owner.borrow().bytes.len);
            try list.appendFrom(owner);
        }
    }
    try t.expectEqual(19, list.len());
}

/// Knows where it lies, as an owner bound to its address does.
const Placed = struct {
    at: *const Placed,
    pub fn moveInto(self: *Placed, destination: *Placed) void {
        destination.at = destination;
        self.* = undefined;
    }
    fn expectPlaced(self: *Placed) void {
        std.debug.assert(self.at == self);
    }
};

test "a growing list never lets an allocator move what has a move of its own" {
    var elsewhere: Elsewhere = .{ .gpa = t.allocator };
    var list: b.List(Placed) = .init(elsewhere.allocator(), 100);
    defer list.deinit(Placed.expectPlaced);
    for (0..100) |_| {
        var one: Placed = undefined;
        one.at = &one;
        try list.insertFrom(list.len() / 2, &one);
        for (list.items()) |*entry| try t.expectEqual(entry, entry.at);
    }
    try list.truncate(90, Placed.expectPlaced);
    const entries = try list.toOwnedSlice();
    defer elsewhere.allocator().free(entries);
    for (entries) |*entry| try t.expectEqual(entry, entry.at);
}
