//! Runs of one type on a region of their own: a run is a start and a length, its items contiguous
//! and never moved while it lives. A freed run returns to the pool, never to the system until the
//! pool ends. A freed run of up to `bin_max` items waits in a bin of its length, as dlmalloc's
//! fast bins do, and an allocation of that length takes it back with no search; a longer one is
//! coalesced with its free neighbours at once. Otherwise allocation is first fit in index order
//! over the joined spans, the binned runs joined first when no span fits, else growth at the end,
//! so the pool grows only when no joined free span holds the run. The joined spans live in a B+
//! tree of 512-byte nodes augmented with each subtree's longest span, so a fit is found in a walk
//! from the root. A bit an item, on a region of its own, says which items are free, so a run freed
//! twice, or one overlapping a free run, stops in every build without a search.
const std = @import("std");
const Region = @import("../Region.zig");
const Index = @import("index.zig").Index;
const SlotPool = @import("slot_pool.zig").SlotPool;
const assert = @import("../assert.zig");

/// The longest run a bin holds; longer runs join the tree when freed (`RunPool(T, Tag).bin_max`).
const longest_binned = 64;

pub fn RunPool(comptime T: type, comptime Tag: type) type {
    return struct {
        const Self = @This();
        pub const Run = struct {
            start: Index(Tag, u32),
            len: u32,
        };
        pub const Error = Region.Error;
        /// The longest run a bin holds: a freed run of up to this many items waits unjoined.
        pub const bin_max = longest_binned;

        /// Private: the region the items grow on.
        aegis_region: Region,
        /// Private: the items pushed so far, at the region's top; every run and free span lies in
        /// them.
        aegis_items: []T = &.{},
        /// Private: the free spans below `end`.
        aegis_free_spans: Spans,
        /// Private: the runs holding items. Free spans are separated by them, so there are never
        /// more spans than runs, which bounds the tree a free may need.
        aegis_runs: u32 = 0,
        /// Private: which items are free, binned or joined.
        aegis_freed: Freed,

        /// The pool owns the three regions from here on: `items` for the runs, `nodes` for the free
        /// spans' tree, and `freed` for one bit an item, in words of eight bytes: an eighth of the
        /// items' bytes for a pool of bytes, a 64th for items of eight. Size `freed` by the most
        /// items the pool may hold; past any region's limit an allocation is `LimitExceeded`.
        pub fn init(items: Region, nodes: Region, freed: Region) Self {
            return .{
                .aegis_region = items,
                .aegis_free_spans = .{ .nodes = .init(nodes) },
                .aegis_freed = .{ .region = freed },
            };
        }
        /// Returns the regions; values in the runs are the caller's to have cleaned.
        pub fn deinit(p: *Self) void {
            p.aegis_freed.region.deinit();
            p.aegis_free_spans.nodes.deinit();
            p.aegis_region.deinit();
            p.* = undefined;
        }
        /// `n` items, uninitialized: the newest freed run of exactly `n` items its bin holds, else
        /// the first joined free span that holds them in index order, else the same after every
        /// binned run joins its neighbours, else room at the end. The pool grows only when no
        /// joined free span holds `n`.
        pub fn alloc(p: *Self, n: u32) Error!Run {
            if (n == 0) return .{ .start = @fromBackingInt(0), .len = 0 };
            const spans = &p.aegis_free_spans;
            // Every node the tree and the bins can need once this run exists, so no free ever fails.
            try spans.reserve(p.aegis_runs + 1 + spans.binned_runs);
            defer p.aegis_runs += 1;
            if (n <= bin_max and spans.bins[n] != Spans.none) {
                const start = spans.binPop(n);
                p.aegis_freed.take(start, n);
                return runAt(start, n);
            }
            if (spans.firstFit(n)) |span| return p.take(span, n);
            if (spans.binned_runs != 0) {
                p.joinBins();
                if (spans.firstFit(n)) |span| return p.take(span, n);
            }
            const start = p.end();
            try p.grow(n);
            return runAt(start, n);
        }
        inline fn runAt(start: u32, n: u32) Run {
            return .{ .start = @fromBackingInt(start), .len = n };
        }
        /// The front `n` items of the tree's `span`.
        fn take(p: *Self, span: Span, n: u32) Run {
            const spans = &p.aegis_free_spans;
            if (span.len == n) spans.remove(span.start) else spans.set(span.start, span.start + n, span.len - n);
            p.aegis_freed.take(span.start, n);
            return runAt(span.start, n);
        }
        /// Every binned run back into the tree, joined with its free neighbours there.
        fn joinBins(p: *Self) void {
            const spans = &p.aegis_free_spans;
            while (spans.binned != 0) {
                const len: u32 = @ctz(spans.binned) + 1;
                while (spans.bins[len] != Spans.none) p.release(spans.binPop(len), len);
            }
        }
        fn grow(p: *Self, n: u32) Error!void {
            try p.aegis_freed.cover(std.math.add(u32, p.end(), n) catch return error.LimitExceeded);
            p.aegis_items = try p.aegis_region.extend(T, p.aegis_items, n);
        }
        /// One past the last item pushed: at most a u32's range, as `grow` holds it.
        inline fn end(p: *const Self) u32 {
            return @intCast(p.aegis_items.len); // safe: grow keeps the items within a u32's count
        }
        /// The run at `n` items: in place when it shrinks, when the span after it is free and
        /// long enough, or when it ends the pool; else a new run with the items copied and the old
        /// one freed.
        pub fn realloc(p: *Self, run: Run, n: u32) Error!Run {
            p.check(run);
            if (run.len == 0) return p.alloc(n);
            if (n == 0) {
                p.free(run);
                return .{ .start = @fromBackingInt(0), .len = 0 };
            }
            const start = run.start.raw();
            if (n <= run.len) {
                p.aegis_freed.give(start + n, run.len - n);
                p.release(start + n, run.len - n);
                return .{ .start = run.start, .len = n };
            }
            const more = n - run.len;
            const after = start + run.len;
            if (after == p.end()) {
                try p.grow(more);
                return .{ .start = run.start, .len = n };
            }
            if (p.aegis_free_spans.atOrAfter(after)) |next| if (next.start == after and next.len >= more) {
                if (next.len == more) p.aegis_free_spans.remove(next.start) else p.aegis_free_spans.set(next.start, next.start + more, next.len - more);
                p.aegis_freed.take(next.start, more);
                return .{ .start = run.start, .len = n };
            };
            const moved = try p.alloc(n);
            @memcpy(p.slice(moved)[0..run.len], p.slice(run));
            p.free(run);
            return moved;
        }
        /// Returns the run's items to the pool: a run of up to `bin_max` items to the bin of its
        /// length, unjoined until an allocation needs the joined spans, a longer one, or one ending
        /// the pool, joined with its free neighbours at once. A run outside the pool, and one that
        /// overlaps a free run (freed twice), stop in every build.
        pub fn free(p: *Self, freed: Run) void {
            p.check(freed);
            if (freed.len == 0) return;
            const start = freed.start.raw();
            const spans = &p.aegis_free_spans;
            p.aegis_freed.give(start, freed.len);
            p.aegis_runs -= 1;
            if (freed.len <= bin_max and start + freed.len != p.end()) {
                spans.binPush(.{ .start = start, .len = freed.len });
                return;
            }
            p.release(start, freed.len);
        }
        fn release(p: *Self, start: u32, len: u32) void {
            if (len == 0) return;
            const spans = &p.aegis_free_spans;
            var merged: Span = .{ .start = start, .len = len };
            const before = if (start == 0) null else spans.below(start);
            const after = spans.atOrAfter(start);
            if (before) |b| assert.invariant(b.start + b.len <= start, "run freed twice or overlapping a free run");
            if (after) |a| assert.invariant(start + len <= a.start, "run freed twice or overlapping a free run");
            const joins_before = if (before) |b| b.start + b.len == start else false;
            if (after) |a| if (start + len == a.start) {
                spans.remove(a.start);
                merged.len += a.len;
            };
            if (joins_before) {
                const b = before.?;
                merged = .{ .start = b.start, .len = b.len + merged.len };
            }
            if (merged.start + merged.len == p.end()) {
                // The pool's last items: the end comes back to the span's start.
                if (joins_before) spans.remove(merged.start);
                p.aegis_freed.take(merged.start, merged.len);
                p.aegis_items = p.aegis_region.truncate(T, p.aegis_items, merged.start);
            } else if (joins_before) {
                spans.set(merged.start, merged.start, merged.len);
            } else {
                spans.insert(merged);
            }
        }
        inline fn check(p: *const Self, run: Run) void {
            assert.invariant(run.len <= p.aegis_items.len and run.start.raw() <= p.aegis_items.len - run.len, "run outside its pool");
        }
        /// The run's items, valid until it is freed or the pool ends, whatever else is allocated.
        pub fn slice(p: *const Self, run: Run) []T {
            p.check(run);
            return p.aegis_items[run.start.raw()..][0..run.len];
        }
        /// Every run back at once, pages kept committed; every earlier run is outside the pool.
        pub fn recycleAll(p: *Self) void {
            p.aegis_free_spans.clear();
            p.aegis_freed.clear();
            p.aegis_items = p.aegis_region.truncate(T, p.aegis_items, 0);
            p.aegis_runs = 0;
        }
        /// The items in runs: pushed and not free, joined or binned.
        pub fn used(p: *const Self) usize {
            return p.end() - p.aegis_free_spans.total - p.aegis_free_spans.binned_items;
        }
    };
}

/// A bit an item of the pool, set while the item is free: a run of up to 64 items is one word, or two
/// where it crosses into the next. The bits from the pool's end on are zero.
const Freed = struct {
    region: Region,
    words: []u64 = &.{},

    const word_bits = 64;

    /// The words a range of items covers, each with the range's bits in it.
    const Range = struct {
        at: u32,
        left: u32,

        const Part = struct { word: usize, mask: u64 };

        fn next(r: *Range) ?Part {
            if (r.left == 0) return null;
            const low = r.at % word_bits;
            const n = @min(r.left, word_bits - low);
            const ones = @as(u64, std.math.maxInt(u64)) >> @intCast(word_bits - n); // safe: n is 1 to 64
            defer {
                r.at +%= n; // the last range may end one past the largest u32
                r.left -= n;
            }
            return .{ .word = r.at / word_bits, .mask = ones << @intCast(low) }; // safe: low is under 64
        }
    };

    /// Words for a pool of `items` items, the new ones zero.
    fn cover(f: *Freed, items: u32) Region.Error!void {
        const need = items / word_bits + @intFromBool(items % word_bits != 0);
        const had = f.words.len;
        if (need <= had) return;
        f.words = try f.region.extend(u64, f.words, need - had);
        @memset(f.words[had..], 0);
    }
    /// The items become free; any that is free already stops the program.
    fn give(f: *Freed, start: u32, len: u32) void {
        var range: Range = .{ .at = start, .left = len };
        while (range.next()) |part| {
            assert.invariant(f.words[part.word] & part.mask == 0, "run freed twice or overlapping a free run");
            f.words[part.word] |= part.mask;
        }
    }
    /// The items are free no longer: in a run, or past the pool's end.
    fn take(f: *Freed, start: u32, len: u32) void {
        var range: Range = .{ .at = start, .left = len };
        while (range.next()) |part| f.words[part.word] &= ~part.mask;
    }
    fn clear(f: *Freed) void {
        f.words = f.region.truncate(u64, f.words, 0);
    }
};

/// A free span: `len` items from `start`.
const Span = struct { start: u32, len: u32 };

/// The free spans, ordered by start, in a B+ tree whose entries carry the longest span below
/// them. A node's keys are lower bounds of its children's starts, so a span may move its start up
/// in place: where it reaches the next child's key, that key moves up to the span's end.
///
/// Beside the tree, freed runs of up to `bin_max` items wait unjoined in a bin per length: a stack
/// of starts in chunks, each a node's `keys`, linked through `children[0]`. Binned runs are free
/// but not yet joined: a tree span's neighbours are runs or binned runs, never other tree spans.
const Spans = struct {
    nodes: Nodes,
    root: u32 = none,
    height: u32 = 0,
    /// The items in the tree's spans.
    total: u32 = 0,
    /// Each length's newest chunk of binned starts, or none; `bins[0]` is unused.
    bins: [longest_binned + 1]u32 = @splat(none),
    /// Bit `len - 1` is set while `bins[len]` holds a run.
    binned: u64 = 0,
    /// The runs and the items in the bins.
    binned_runs: u32 = 0,
    binned_items: u32 = 0,

    const none = std.math.maxInt(u32);
    const fanout = 42;
    const least = fanout / 2;
    const Node = struct {
        count: u32,
        leaf: bool,
        /// A leaf's span starts, or a lower bound of each child's.
        keys: [fanout]u32,
        /// A leaf's span lengths, or each child's longest.
        sizes: [fanout]u32,
        children: [fanout]u32,

        fn longest(n: *const Node) u32 {
            var m: u32 = 0;
            for (n.sizes[0..n.count]) |size| m = @max(m, size);
            return m;
        }
        /// The last entry whose key is at most `key`, else the first.
        fn route(n: *const Node, key: u32) u32 {
            var k: u32 = 0;
            while (k + 1 < n.count and n.keys[k + 1] <= key) k += 1;
            return k;
        }
        fn insertAt(n: *Node, k: u32, key: u32, size: u32, child: u32) void {
            var i = n.count;
            while (i > k) : (i -= 1) {
                n.keys[i] = n.keys[i - 1];
                n.sizes[i] = n.sizes[i - 1];
                n.children[i] = n.children[i - 1];
            }
            n.keys[k] = key;
            n.sizes[k] = size;
            n.children[k] = child;
            n.count += 1;
        }
        fn removeAt(n: *Node, k: u32) void {
            for (k..n.count - 1) |i| {
                n.keys[i] = n.keys[i + 1];
                n.sizes[i] = n.sizes[i + 1];
                n.children[i] = n.children[i + 1];
            }
            n.count -= 1;
        }
        /// Moves entries `from..` of `n` to the end of `into`.
        fn moveTail(n: *Node, from: u32, into: *Node) void {
            for (from..n.count) |i| into.insertAt(into.count, n.keys[i], n.sizes[i], n.children[i]);
            n.count = from;
        }
    };
    comptime {
        std.debug.assert(@sizeOf(Node) == 512);
    }
    const Nodes = SlotPool(Node, Node, .{});

    fn node(s: *const Spans, i: u32) *Node {
        return s.nodes.get(@fromBackingInt(i));
    }
    fn make(s: *Spans, leaf: bool) u32 {
        const created = s.nodes.create() catch assert.never("run pool tree outgrew its reserved nodes");
        created.value.count = 0;
        created.value.leaf = leaf;
        return created.handle.raw();
    }
    /// Room for `spans` free runs, tree spans and binned runs together, and one change. The
    /// tree's spans are separated by runs or binned runs, so they never outnumber them. Every tree
    /// node but the root holds at least `least` entries, so the leaves number at most spans / 21 + 1
    /// and the nodes above them a twentieth of that plus one a level; a change splits at most one
    /// node a level and adds a root, and a 32-bit tree is at most eight levels deep: spans / 20 + 20
    /// covers them all. The bins take a chunk per `fanout` runs and a partial chunk per length.
    fn reserve(s: *Spans, spans: u32) Region.Error!void {
        const need = spans / 20 + 20 + spans / fanout + longest_binned + 1;
        try s.nodes.reserve(need -| @as(u32, @intCast(s.nodes.len())));
    }
    fn clear(s: *Spans) void {
        s.nodes.recycleAll();
        const nodes = s.nodes;
        s.* = .{ .nodes = nodes };
    }

    fn bit(len: u32) u64 {
        return @as(u64, 1) << @intCast(len - 1);
    }
    /// Puts a freed run on its length's bin, unjoined.
    fn binPush(s: *Spans, span: Span) void {
        const head = s.bins[span.len];
        if (head == none or s.node(head).count == fanout) {
            const chunk = s.make(true);
            s.node(chunk).children[0] = head;
            s.bins[span.len] = chunk;
        }
        const nd = s.node(s.bins[span.len]);
        nd.keys[nd.count] = span.start;
        nd.count += 1;
        s.binned |= bit(span.len);
        s.binned_runs += 1;
        s.binned_items += span.len;
    }
    /// The newest binned run of `len` items, taken off its bin; the bin holds one.
    fn binPop(s: *Spans, len: u32) u32 {
        const head = s.bins[len];
        const nd = s.node(head);
        nd.count -= 1;
        const start = nd.keys[nd.count];
        if (nd.count == 0) {
            s.bins[len] = nd.children[0];
            s.nodes.free(@fromBackingInt(head));
            if (s.bins[len] == none) s.binned &= ~bit(len);
        }
        s.binned_runs -= 1;
        s.binned_items -= len;
        return start;
    }
    /// The span with the least start whose length is at least `n`.
    fn firstFit(s: *const Spans, n: u32) ?Span {
        if (s.root == none) return null;
        var at = s.root;
        descend: while (true) {
            const nd = s.node(at);
            for (0..nd.count) |k| if (nd.sizes[k] >= n) {
                if (nd.leaf) return .{ .start = nd.keys[k], .len = nd.sizes[k] };
                at = nd.children[k];
                continue :descend;
            };
            if (at == s.root) return null;
            assert.never("run pool tree's lengths disagree with its spans");
        }
    }
    /// The span with the greatest start below `key`.
    fn below(s: *const Spans, key: u32) ?Span {
        return if (s.root == none) null else s.belowIn(s.root, key);
    }
    fn belowIn(s: *const Spans, at: u32, key: u32) ?Span {
        const nd = s.node(at);
        var k = nd.count;
        while (k > 0) {
            k -= 1;
            if (nd.keys[k] >= key) continue;
            if (nd.leaf) return .{ .start = nd.keys[k], .len = nd.sizes[k] };
            if (s.belowIn(nd.children[k], key)) |found| return found;
        }
        return null;
    }
    /// The span with the least start at or above `key`.
    fn atOrAfter(s: *const Spans, key: u32) ?Span {
        return if (s.root == none) null else s.atOrAfterIn(s.root, key);
    }
    fn atOrAfterIn(s: *const Spans, at: u32, key: u32) ?Span {
        const nd = s.node(at);
        if (nd.leaf) {
            for (0..nd.count) |k| if (nd.keys[k] >= key) return .{ .start = nd.keys[k], .len = nd.sizes[k] };
            return null;
        }
        for (nd.route(key)..nd.count) |k| if (s.atOrAfterIn(nd.children[k], key)) |found| return found;
        return null;
    }

    fn insert(s: *Spans, span: Span) void {
        s.total += span.len;
        if (s.root == none) {
            s.root = s.make(true);
            s.node(s.root).insertAt(0, span.start, span.len, 0);
            return;
        }
        if (s.insertIn(s.root, span)) |split| {
            const old = s.root;
            const top = s.make(false);
            const nd = s.node(top);
            const left = s.node(old);
            nd.insertAt(0, left.keys[0], left.longest(), old);
            nd.insertAt(1, split.key, split.size, split.node);
            s.root = top;
            s.height += 1;
        }
    }
    const Split = struct { node: u32, key: u32, size: u32 };
    fn insertIn(s: *Spans, at: u32, span: Span) ?Split {
        const nd = s.node(at);
        var k: u32 = undefined;
        var child: u32 = 0;
        var size = span.len;
        var key = span.start;
        if (nd.leaf) {
            k = 0;
            while (k < nd.count and nd.keys[k] < span.start) k += 1;
        } else {
            const into = nd.route(span.start);
            if (span.start < nd.keys[into]) nd.keys[into] = span.start;
            const split = s.insertIn(nd.children[into], span);
            nd.sizes[into] = s.node(nd.children[into]).longest();
            const made = split orelse return null;
            k = into + 1;
            child = made.node;
            size = made.size;
            key = made.key;
        }
        if (nd.count < fanout) {
            nd.insertAt(k, key, size, child);
            return null;
        }
        const right_at = s.make(nd.leaf);
        const right = s.node(right_at);
        nd.moveTail(least, right);
        if (k <= least) nd.insertAt(k, key, size, child) else right.insertAt(k - least, key, size, child);
        return .{ .node = right_at, .key = right.keys[0], .size = right.longest() };
    }

    fn remove(s: *Spans, start: u32) void {
        s.total -= s.removeIn(s.root, start);
        const root = s.node(s.root);
        if (root.leaf and root.count == 0) {
            s.nodes.free(@fromBackingInt(s.root));
            s.root = none;
        } else if (!root.leaf and root.count == 1) {
            const only = root.children[0];
            s.nodes.free(@fromBackingInt(s.root));
            s.root = only;
            s.height -= 1;
        }
    }
    /// Removes the span at `start` below `at`; returns its length.
    fn removeIn(s: *Spans, at: u32, start: u32) u32 {
        const nd = s.node(at);
        if (nd.leaf) {
            for (0..nd.count) |k| if (nd.keys[k] == start) {
                const len = nd.sizes[k];
                nd.removeAt(@intCast(k));
                return len;
            };
            assert.never("run pool tree lost a free span");
        }
        const k = nd.route(start);
        const len = s.removeIn(nd.children[k], start);
        const child = s.node(nd.children[k]);
        if (child.count >= least or nd.count == 1) {
            nd.sizes[k] = child.longest();
            return len;
        }
        // Too few entries: take one from a sibling that can spare it, else join the sibling.
        const left_k = if (k > 0) k - 1 else k;
        const left = s.node(nd.children[left_k]);
        const right = s.node(nd.children[left_k + 1]);
        // Where the two siblings' entries meet, the bound is the greater of this node's key for
        // the right one and the right one's own first key: either may lie below the right one's
        // starts (its first span taken, or this key moved up by `setIn`), and the lower may lie
        // below starts the left one holds. Every entry that moves across keeps the greater.
        right.keys[0] = @max(right.keys[0], nd.keys[left_k + 1]);
        if (left.count + right.count <= fanout) {
            right.moveTail(0, left);
            s.nodes.free(@fromBackingInt(nd.children[left_k + 1]));
            nd.removeAt(left_k + 1);
        } else if (left.count > right.count) {
            const last = left.count - 1;
            right.insertAt(0, left.keys[last], left.sizes[last], left.children[last]);
            left.count = last;
            nd.keys[left_k + 1] = right.keys[0];
            nd.sizes[left_k + 1] = right.longest();
        } else {
            left.insertAt(left.count, right.keys[0], right.sizes[0], right.children[0]);
            right.removeAt(0);
            nd.keys[left_k + 1] = right.keys[0];
            nd.sizes[left_k + 1] = right.longest();
        }
        nd.sizes[left_k] = left.longest();
        return len;
    }

    /// Moves the span at `start` to `to` (never below it, never to or past the next span) with
    /// `len` items.
    fn set(s: *Spans, start: u32, to: u32, len: u32) void {
        s.total = s.total - s.setIn(s.root, start, to, len) + len;
    }
    fn setIn(s: *Spans, at: u32, start: u32, to: u32, len: u32) u32 {
        const nd = s.node(at);
        if (nd.leaf) {
            for (0..nd.count) |k| if (nd.keys[k] == start) {
                const old = nd.sizes[k];
                nd.keys[k] = to;
                nd.sizes[k] = len;
                return old;
            };
            assert.never("run pool tree lost a free span");
        }
        const k = nd.route(start);
        const old = s.setIn(nd.children[k], start, to, len);
        nd.sizes[k] = s.node(nd.children[k]).longest();
        // The next child's key is a lower bound of its starts, below them where its first span
        // was taken or moved up, and a span of this child that grew by a join can reach past it:
        // its start moved there would be routed to the next child. The span's end is at most the
        // next span's start (free spans never touch), so it bounds the next child as well.
        if (k + 1 < nd.count and nd.keys[k + 1] <= to) nd.keys[k + 1] = to + len;
        return old;
    }
};
