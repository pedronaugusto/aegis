//! A list whose positions are a type, and a set of such positions.
const std = @import("std");
const assert = @import("../../assert.zig");
const Region = @import("../../Region.zig");
const index = @import("../index.zig");
const move = @import("../../move.zig");

fn wantIndex(comptime name: []const u8, comptime I: type) void {
    const message = name ++ " is indexed by a handle.Index, not by " ++ @typeName(I);
    if (@typeInfo(I) != .@"enum" or !@hasDecl(I, "Domain") or !@hasDecl(I, "Representation")) @compileError(message);
    if (I != index.Index(I.Domain, I.Representation)) @compileError(message);
}

/// A list on a region of its own, named by `I`, an `Index`: what `append` returns, and all that `get`
/// takes. It only grows, so an index stays good, and its value where it is, until `clear`. The largest
/// index of `I` is never given, so `OptionalIndex` holds every one.
pub fn IndexList(comptime T: type, comptime I: type) type {
    wantIndex("IndexList", I);
    return struct {
        const Self = @This();
        pub const Index = I;
        pub const Error = Region.Error;
        /// A value and its index.
        pub const Entry = struct { index: I, value: *T };
        pub const ConstEntry = struct { index: I, value: *const T };

        /// Private: the list's own region; it is the region's only grower.
        aegis_region: Region,
        /// Private: use items.
        aegis_items: []T = &.{},

        /// The list owns `region` from here on.
        pub fn init(region: Region) Self {
            return .{ .aegis_region = region };
        }
        pub fn len(self: *const Self) usize {
            return self.aegis_items.len;
        }
        /// The values in the order of their indexes.
        pub fn items(self: *Self) []T {
            return self.aegis_items;
        }
        pub fn itemsConst(self: *const Self) []const T {
            return self.aegis_items;
        }
        /// Copies `value` to the end and returns its index. `LimitExceeded` past the region's limit or
        /// `I`'s largest index, with the list as it was.
        pub fn append(self: *Self, value: T) Error!I {
            if (comptime move.declares(T)) @compileError("IndexList: append copies its value, and " ++ @typeName(T) ++ " declares moveInto: use appendFrom");
            const i = try self.grow();
            self.aegis_items[i] = value;
            return @fromBackingInt(@intCast(i)); // safe: grow refuses a position past I's
        }
        /// Moves `value` to the end, by its `moveInto` when `T` declares it, else by assignment, and
        /// returns its index; a refusal leaves it and the list as they were.
        pub fn appendFrom(self: *Self, value: *T) Error!I {
            const i = try self.grow();
            move.into(T, value, &self.aegis_items[i]);
            return @fromBackingInt(@intCast(i)); // safe: grow refuses a position past I's
        }
        fn grow(self: *Self) Error!usize {
            const i = self.aegis_items.len;
            if (i >= std.math.maxInt(I.Representation)) return error.LimitExceeded;
            self.aegis_items = try self.aegis_region.extend(T, self.aegis_items, 1);
            return i;
        }
        /// The value at `i`. An index the list does not hold stops in every build: one from another list
        /// of the same `I`, or from before a `clear`, is not told apart where it is in range.
        pub inline fn get(self: *Self, i: I) *T {
            assert.invariant(i.raw() < self.aegis_items.len, "index outside its list");
            return &self.aegis_items[@intCast(i.raw())]; // safe: below a slice's length
        }
        pub inline fn getConst(self: *const Self, i: I) *const T {
            assert.invariant(i.raw() < self.aegis_items.len, "index outside its list");
            return &self.aegis_items[@intCast(i.raw())]; // safe: below a slice's length
        }
        /// The values with their indexes, in order. A value appended during the walk is met.
        pub const Iterator = struct {
            /// Private: use next.
            aegis_list: *Self,
            aegis_next: usize = 0,
            pub fn next(self: *Iterator) ?Entry {
                const i = self.aegis_next;
                if (i >= self.aegis_list.aegis_items.len) return null;
                self.aegis_next = i + 1;
                return .{ .index = @fromBackingInt(@intCast(i)), .value = &self.aegis_list.aegis_items[i] }; // safe: grow gave this position
            }
        };
        /// `Iterator` over a `const` list, its values read-only.
        pub const IteratorConst = struct {
            /// Private: use next.
            aegis_list: *const Self,
            aegis_next: usize = 0,
            pub fn next(self: *IteratorConst) ?ConstEntry {
                const i = self.aegis_next;
                if (i >= self.aegis_list.aegis_items.len) return null;
                self.aegis_next = i + 1;
                return .{ .index = @fromBackingInt(@intCast(i)), .value = &self.aegis_list.aegis_items[i] }; // safe: grow gave this position
            }
        };
        pub fn iterator(self: *Self) Iterator {
            return .{ .aegis_list = self };
        }
        pub fn iteratorConst(self: *const Self) IteratorConst {
            return .{ .aegis_list = self };
        }
        /// Cleans every value, first to last, and starts again at index 0, the pages kept.
        pub fn clear(self: *Self, comptime cleanup: fn (*T) void) void {
            for (self.aegis_items) |*value| cleanup(value);
            self.aegis_items = self.aegis_region.truncate(T, self.aegis_items, 0);
        }
        pub fn deinit(self: *Self, comptime cleanup: fn (*T) void) void {
            for (self.aegis_items) |*value| cleanup(value);
            self.aegis_region.deinit();
            self.* = undefined;
        }
    };
}

/// A set of indexes of the type `I`, an `Index`, one bit each, on a region of its own. The region's
/// limit bounds the largest index it takes: 8 indexes a byte.
pub fn IndexSet(comptime I: type) type {
    wantIndex("IndexSet", I);
    return struct {
        const Self = @This();
        pub const Index = I;
        pub const Error = Region.Error;
        const Word = usize;
        const Bit = std.math.Log2Int(Word);
        /// An index in at least 64 bits: a narrow one does not hold a word's size.
        const Place = @Int(.unsigned, @max(64, @bitSizeOf(I.Representation)));

        /// Private: the set's own region; it is the region's only grower.
        aegis_region: Region,
        /// Private: a bit for each index below their number.
        aegis_words: []Word = &.{},
        /// Private: the bits set.
        aegis_used: usize = 0,

        /// The set owns `region` from here on.
        pub fn init(region: Region) Self {
            return .{ .aegis_region = region };
        }
        pub fn deinit(self: *Self) void {
            self.aegis_region.deinit();
            self.* = undefined;
        }
        /// How many indexes are in it.
        pub fn len(self: *const Self) usize {
            return self.aegis_used;
        }
        fn mask(i: I) Word {
            const place: Place = i.raw();
            return @as(Word, 1) << @as(Bit, @truncate(place));
        }
        fn wordAt(i: I) Place {
            return @as(Place, i.raw()) / @bitSizeOf(Word);
        }
        /// The index's word, or null past the last one the set has.
        fn wordOf(self: *const Self, i: I) ?*Word {
            const at = wordAt(i);
            return if (at < self.aegis_words.len) &self.aegis_words[@intCast(at)] else null; // safe: below a slice's length
        }
        /// Puts `i` in, and returns whether it was not there before. An index past what the region holds
        /// is `LimitExceeded`, with the set as it was.
        pub fn insert(self: *Self, i: I) Error!bool {
            const word = self.wordOf(i) orelse try self.reach(i);
            if (word.* & mask(i) != 0) return false;
            word.* |= mask(i);
            self.aegis_used += 1;
            return true;
        }
        /// Room up to `i`, every new index absent.
        fn reach(self: *Self, i: I) Error!*Word {
            const before = self.aegis_words.len;
            const at = std.math.cast(usize, wordAt(i)) orelse return error.LimitExceeded;
            const more = std.math.add(usize, at - before, 1) catch return error.LimitExceeded;
            self.aegis_words = try self.aegis_region.extend(Word, self.aegis_words, more);
            @memset(self.aegis_words[before..], 0);
            return &self.aegis_words[at];
        }
        /// Takes `i` out, and returns whether it was there.
        pub fn remove(self: *Self, i: I) bool {
            const word = self.wordOf(i) orelse return false;
            if (word.* & mask(i) == 0) return false;
            word.* &= ~mask(i);
            self.aegis_used -= 1;
            return true;
        }
        pub fn contains(self: *const Self, i: I) bool {
            const word = self.wordOf(i) orelse return false;
            return word.* & mask(i) != 0;
        }
        /// The indexes in the set, from the smallest. The one it stands on may be removed; an index put
        /// in or taken out ahead of it, in the word it reads, may still be missed or met.
        pub const Iterator = struct {
            /// Private: use next.
            aegis_set: *const Self,
            aegis_word: usize = 0,
            aegis_left: Word,
            pub fn next(self: *Iterator) ?I {
                while (self.aegis_left == 0) {
                    if (self.aegis_word + 1 >= self.aegis_set.aegis_words.len) return null;
                    self.aegis_word += 1;
                    self.aegis_left = self.aegis_set.aegis_words[self.aegis_word];
                }
                const bit = @ctz(self.aegis_left);
                self.aegis_left &= self.aegis_left - 1;
                return @fromBackingInt(@intCast((self.aegis_word * @bitSizeOf(Word)) + bit)); // safe: a bit is set only by an index of I
            }
        };
        pub fn iterator(self: *const Self) Iterator {
            return .{ .aegis_set = self, .aegis_left = if (self.aegis_words.len == 0) 0 else self.aegis_words[0] };
        }
        /// Takes every index out, the pages kept.
        pub fn clear(self: *Self) void {
            @memset(self.aegis_words, 0);
            self.aegis_used = 0;
        }
    };
}
