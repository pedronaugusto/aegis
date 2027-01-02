//! How a `bounded.List` takes more memory: by steps that grow with it and never pass its maximum, and for
//! printed text only once the whole of it is known to fit.
const std = @import("std");
const assert = @import("../assert.zig");
const move = @import("../move.zig");

/// What growing is refused with: the maximum is reached, or the allocator has no more.
pub const Error = std.mem.Allocator.Error || error{Full};

/// The capacity to ask for where at least `least` entries must fit: half as much again and a cache line, so
/// that appends one by one copy each entry a bounded number of times on average, and never above `maximum`.
pub fn step(comptime T: type, least: usize, maximum: usize) usize {
    const line = @max(1, std.atomic.cache_line / @max(1, @sizeOf(T)));
    return @min(maximum, least +| (least / 2 + line));
}

/// `storage` at `wanted` entries, its first `used` kept: in place where the allocator can, else in new memory
/// with the old given back. An entry with a move of its own is moved by it, so never in place. A refusal
/// leaves `storage` as it was. Out of line, so a call that finds room stays short.
pub noinline fn resized(comptime T: type, gpa: std.mem.Allocator, storage: []T, used: usize, wanted: usize) std.mem.Allocator.Error![]T {
    if (comptime !move.declares(T)) {
        if (gpa.remap(storage, wanted)) |same| return same;
    }
    const fresh = try gpa.alloc(T, wanted);
    if (comptime move.declares(T)) {
        for (storage[0..used], fresh[0..used]) |*source, *destination| move.into(T, source, destination);
    } else {
        @memcpy(fresh[0..used], storage[0..used]);
    }
    gpa.free(storage);
    return fresh;
}

/// Whether `values` begin inside `storage`, which a move of the storage would take from under them.
pub fn within(comptime T: type, values: []const T, storage: []const T) bool {
    const at = @intFromPtr(values.ptr) -% @intFromPtr(storage.ptr); // safe: compared against the storage's own extent only
    return at < storage.len * @sizeOf(T);
}

/// Printing writes bytes: refuses, as the program is compiled, a container of anything else.
pub fn printable(comptime T: type) void {
    if (T != u8) @compileError("bounded: print writes bytes, and this holds " ++ @typeName(T));
}

/// Prints after the first `used` bytes of `storage`, which grows by `gpa` where the text does not fit, up to
/// `maximum`; with no `gpa` the text has the room there is. All of it goes in, or both stay as they were.
pub fn print(gpa: ?std.mem.Allocator, storage: *[]u8, used: *usize, maximum: usize, comptime fmt: []const u8, args: anytype) Error!void {
    var printer: Printer = .init(gpa, storage.*, used.*, maximum);
    printer.interface.print(fmt, args) catch return printer.refuse();
    // A formatter that went on after a refusal left a part out.
    if (printer.refusal != null) return printer.refuse();
    storage.* = printer.keep();
    used.* = printer.interface.end;
}

/// Text written after the first `used` bytes of a storage, which stays whole and where it is until
/// the text is complete: what is printed may be read out of the storage itself, and a refusal has nothing to
/// undo. Ended by `keep` or `refuse`.
const Printer = struct {
    /// Writes to `storage` while the text fits there, then to memory of its own.
    interface: std.Io.Writer,
    storage: []u8,
    gpa: ?std.mem.Allocator,
    maximum: usize,
    refusal: ?Error = null,

    const vtable: std.Io.Writer.VTable = .{ .drain = drain, .rebase = rebase };

    /// With no allocator the text has the room there is.
    fn init(gpa: ?std.mem.Allocator, storage: []u8, used: usize, maximum: usize) Printer {
        assert.invariant(used <= storage.len and storage.len <= maximum, "a list's bytes lie in its storage");
        return .{ .interface = .{ .buffer = storage, .end = used, .vtable = &vtable }, .storage = storage, .gpa = gpa, .maximum = maximum };
    }

    /// The storage that holds the text, the one before given back where the text outgrew it. Only where
    /// nothing was refused.
    fn keep(self: *Printer) []u8 {
        const written = self.interface.buffer;
        if (self.moved()) self.gpa.?.free(self.storage);
        return written;
    }

    /// Gives back what the text took, and says why it did not go in.
    fn refuse(self: *Printer) Error {
        if (self.moved()) self.gpa.?.free(self.interface.buffer);
        return self.refusal orelse error.Full;
    }

    fn moved(self: *const Printer) bool {
        return self.interface.buffer.ptr != self.storage.ptr;
    }

    fn of(w: *std.Io.Writer) *Printer {
        return @alignCast(@fieldParentPtr("interface", w)); // safe: the vtable is installed only on a Printer's interface
    }

    fn room(self: *Printer, more: usize) std.Io.Writer.Error!void {
        const w = &self.interface;
        if (w.buffer.len - w.end >= more) return;
        self.grow(more) catch |err| {
            self.refusal = err;
            return error.WriteFailed;
        };
    }

    fn grow(self: *Printer, more: usize) Error!void {
        const w = &self.interface;
        const gpa = self.gpa orelse return error.Full;
        if (more > self.maximum - w.end) return error.Full;
        const fresh = try gpa.alloc(u8, step(u8, w.end + more, self.maximum));
        @memcpy(fresh[0..w.end], w.buffer[0..w.end]);
        if (self.moved()) gpa.free(w.buffer);
        w.buffer = fresh;
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const count = std.Io.Writer.countSplat(data, splat);
        try of(w).room(count);
        for (data[0 .. data.len - 1]) |bytes| {
            @memcpy(w.buffer[w.end..][0..bytes.len], bytes);
            w.end += bytes.len;
        }
        const pattern = data[data.len - 1];
        for (0..splat) |_| {
            @memcpy(w.buffer[w.end..][0..pattern.len], pattern);
            w.end += pattern.len;
        }
        return count;
    }

    fn rebase(w: *std.Io.Writer, preserve: usize, least: usize) std.Io.Writer.Error!void {
        // Nothing written is let go before the end, so all of it is preserved.
        _ = preserve;
        try of(w).room(least);
    }
};
