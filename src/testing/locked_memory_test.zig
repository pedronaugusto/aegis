//! Locked memory as the system itself reports it, and what is left when the system refuses.
const std = @import("std");
const builtin = @import("builtin");
const root = @import("../root.zig");
const LockedMemory = root.secret.LockedMemory;
const t = std.testing;

/// Locked memory, or a skipped test where this process may lock none: a limit of the machine's, which the
/// test cannot lift.
fn taken(len: usize, comptime options: LockedMemory.Options) !LockedMemory {
    return LockedMemory.init(.fromRaw(len), options) catch |err| switch (err) {
        error.LockedMemoryLimitExceeded, error.PermissionDenied => return error.SkipZigTest,
        else => |other| return other,
    };
}

test "locked memory is whole pages, zeroed, and serves the secret owners" {
    var locked = try taken(1, .{});
    defer locked.deinit();
    const page = std.heap.pageSize();
    try t.expectEqual(page, locked.memory().len);
    try t.expectEqual(@as(usize, 0), @intFromPtr(locked.memory().ptr) % page);
    for (locked.memory()) |byte| try t.expectEqual(@as(u8, 0), byte);

    var region: root.Region = .fixed(locked.memory());
    defer region.deinit();
    const key = try region.create(root.Secret([32]u8));
    key.* = .init(@splat(7));
    defer key.deinit();
    const gpa = region.allocator();
    var text = try root.SecretBytes.init(gpa, 16);
    defer text.deinit(gpa);
    try text.replace("passphrase");
    const start = @intFromPtr(locked.memory().ptr);
    for ([_]usize{ @intFromPtr(key), @intFromPtr(text.expose().ptr) }) |at| try t.expect(at >= start and at < start + page);
    try t.expectError(error.OutOfMemory, root.SecretBytes.init(gpa, page));
}

test "locked memory of no bytes is a page, and of more bytes than there are is an error" {
    var least = try taken(0, .{});
    defer least.deinit();
    try t.expectEqual(std.heap.pageSize(), least.memory().len);
    for ([_]usize{ std.math.maxInt(usize), std.math.maxInt(usize) - std.heap.pageSize() }) |len|
        try t.expectError(error.OutOfMemory, LockedMemory.init(.fromRaw(len), .{}));
}

test "a lock the system refuses is an error with nothing handed out" {
    LockedMemory.testing.refuse_lock = true;
    defer LockedMemory.testing.refuse_lock = false;
    try t.expectError(error.LockedMemoryLimitExceeded, LockedMemory.init(.fromRaw(1), .{}));
}

/// One mapping of /proc/self/smaps (proc_pid_smaps(5)).
const Mapping = struct { permissions: []const u8, flags: []const u8 };

/// The mapping that holds `address`.
fn mappingAt(smaps: []const u8, address: usize) ?Mapping {
    var found: ?[]const u8 = null;
    var lines = std.mem.tokenizeScalar(u8, smaps, '\n');
    while (lines.next()) |line| {
        if (found) |permissions| {
            const label = "VmFlags:";
            if (std.mem.startsWith(u8, line, label)) return .{ .permissions = permissions, .flags = line[label.len..] };
            continue;
        }
        // A mapping's first line: `7f0000000000-7f0000001000 rw-p 00000000 00:00 0`.
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const range = words.next() orelse continue;
        const dash = std.mem.findScalar(u8, range, '-') orelse continue;
        const from = std.fmt.parseInt(usize, range[0..dash], 16) catch continue;
        const to = std.fmt.parseInt(usize, range[dash + 1 ..], 16) catch continue;
        if (address >= from and address < to) found = words.next();
    }
    return null;
}

fn hasFlag(flags: []const u8, flag: []const u8) bool {
    var words = std.mem.tokenizeScalar(u8, flags, ' ');
    while (words.next()) |word| if (std.mem.eql(u8, word, flag)) return true;
    return false;
}

test "Linux reports the memory as locked and undumped, and the pages around it as inaccessible" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;
    // An emulator writes this file itself, without the flags the kernel keeps.
    if (builtin.target.cpu.arch != .x86_64 and builtin.target.cpu.arch != .aarch64) return error.SkipZigTest;
    var locked = try taken(1, .{ .undumped = true });
    defer locked.deinit();
    var plain = try taken(1, .{});
    defer plain.deinit();
    const smaps = try root.own.readFile(t.io, std.Io.Dir.cwd(), "/proc/self/smaps", t.allocator, .fromRaw(1 << 24));
    defer t.allocator.free(smaps);
    const start = @intFromPtr(locked.memory().ptr);
    const held = mappingAt(smaps, start) orelse return error.TestUnexpectedResult;
    try t.expectEqualStrings("rw-p", held.permissions);
    // ThreadSanitizer's runtime answers `mlock` itself and locks nothing.
    const locks = !builtin.sanitize_thread;
    try t.expect(hasFlag(held.flags, "lo") == locks and hasFlag(held.flags, "dd"));
    for ([_]usize{ start - 1, start + locked.memory().len }) |guard| {
        const outside = mappingAt(smaps, guard) orelse return error.TestUnexpectedResult;
        try t.expectEqualStrings("---p", outside.permissions);
    }
    const dumped = mappingAt(smaps, @intFromPtr(plain.memory().ptr)) orelse return error.TestUnexpectedResult;
    try t.expect(hasFlag(dumped.flags, "lo") == locks and !hasFlag(dumped.flags, "dd"));
}
