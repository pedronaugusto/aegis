//! Memory for secrets that the system never writes to swap: whole pages, locked in RAM, with an
//! inaccessible page before and after them, so an access that runs off either end stops the program. One
//! of these holds many secrets: a region over `memory()` places each, and its allocator serves a
//! `SecretBytes`. Every byte is erased before the pages go back.
//!
//! What it does not do, on any system: a machine that hibernates writes all of its memory to disk; a
//! forked child's copy is not locked; a debugger and a privileged process read what they like; and an
//! access that runs from one secret into the next, inside the memory, is not caught.
const LockedMemory = @This();
const builtin = @import("builtin");
const std = @import("std");
const machine = @import("machine.zig");
const pages = @import("../pages.zig");
const units = @import("../units.zig");

/// Private: the whole reservation, a guard page at each end.
aegis_pages: pages.Pages,

const os = builtin.target.os.tag;

/// Whether this target locks memory at all: `mlock` on Linux, macOS and its siblings and the BSDs,
/// `VirtualLock` on Windows. Elsewhere (freestanding, wasm) `init` does not compile.
pub const available = os == .windows or os == .linux or os.isDarwin() or os.isBSD();

/// Whether this target has a way to leave memory out of a core dump: Linux, FreeBSD and DragonFly.
/// macOS, NetBSD, OpenBSD and Windows have none for memory taken this way, so there `.undumped = true`
/// does not compile, and keeping a dump private is a matter of the machine's settings.
pub const can_be_undumped = pages.can_exclude_from_dumps;

pub const Options = struct {
    /// Leave the memory out of core dumps too. Asked for, never assumed, as not every system can.
    undumped: bool = false,
};

/// `LockedMemoryLimitExceeded` where the process may lock no more (`RLIMIT_MEMLOCK`; on Windows its
/// minimum working set), which macOS and the BSDs also report as `SystemResources`; `PermissionDenied`
/// where it may lock none. With `undumped`, `DumpExclusionRefused` where the kernel refuses that advice.
pub fn InitError(comptime options: Options) type {
    const Base = error{OutOfMemory} || pages.LockError;
    return if (options.undumped) Base || error{DumpExclusionRefused} else Base;
}

/// Test builds only: makes the next lock fail as a process past its limit does.
pub const testing = if (builtin.is_test) struct {
    pub var refuse_lock = false;
} else struct {};

/// At least `len` bytes, zeroed, rounded up to whole pages, one at least. A refusal is an error and
/// leaves nothing taken: memory that could not be locked is never handed out. Locks are counted by the
/// page and scarce (8 MiB for a process on a usual Linux, less on older ones), so take one for all the
/// secrets that live together. Pair success with `defer locked.deinit()`.
pub fn init(len: units.Bytes(usize), comptime options: Options) InitError(options)!LockedMemory {
    if (!available) @compileError("secret.LockedMemory: " ++ @tagName(os) ++ " locks no memory; a SecretBytes or a Secret erases what it holds, and promises no more");
    if (options.undumped and !can_be_undumped) @compileError("secret.LockedMemory: " ++ @tagName(os) ++ " cannot leave this memory out of a dump; without .undumped it is locked, and a dump would hold it");
    const page = std.heap.pageSize();
    const asked = len.add(.fromRaw(page - 1)) catch return error.OutOfMemory;
    const usable = @max(page, std.mem.alignBackward(usize, asked.raw(), page));
    const total = std.math.add(usize, usable, 2 * page) catch return error.OutOfMemory;
    const whole = try pages.reserve(total);
    errdefer pages.release(whole, whole.len);
    // The guards stay as reserved, inaccessible: only what lies between is committed.
    try pages.commit(whole[page..page], usable, usable);
    const locked: LockedMemory = .{ .aegis_pages = whole };
    if (comptime options.undumped) try pages.excludeFromDumps(locked.between());
    if (builtin.is_test and testing.refuse_lock) return error.LockedMemoryLimitExceeded;
    try pages.lock(locked.between());
    return locked;
}

/// The pages between the guards.
fn between(self: *const LockedMemory) pages.Pages {
    const page = std.heap.pageSize();
    return @alignCast(self.aegis_pages[page .. self.aegis_pages.len - page]); // safe: a page past a page boundary
}

/// The locked bytes, zero when they are taken, until `deinit`: `Region.fixed(locked.memory())` places
/// secrets in them. A value copied out of them is a copy like any other.
pub fn memory(self: *const LockedMemory) []u8 {
    return self.between();
}

/// Erases every byte, then gives the pages back. End what lives in them first: the owners and the
/// region over them.
pub fn deinit(self: *LockedMemory) void {
    machine.wipe(self.between());
    pages.unlock(self.between());
    pages.release(self.aegis_pages, self.aegis_pages.len);
    self.* = undefined;
}
