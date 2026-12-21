//! A check's compiles, side by side. Each compile is one Zig process on one core, and the
//! contracts checks list dozens: one after another they are a job's whole time, and past it on a
//! slower runner. They run here as many at once as `PREFLIGHT_JOBS` says, which preflight's plan
//! and a local runner's scheduler set, else the machine's CPUs. Each result is kept at its
//! compile's index, so a check reads them in the order it listed them and checks and reports
//! exactly what it did when it ran them one by one.
const std = @import("std");

/// One compile's run, as `std.process.run` returns it: the caller frees `stdout` and `stderr`
/// with the allocator it passed.
pub const Result = std.process.RunError!std.process.RunResult;

/// The output a compile may write before it is cut off: each check keeps its own.
pub const Limits = struct {
    stdout: std.Io.Limit = .unlimited,
    stderr: std.Io.Limit = .unlimited,
};

/// The compiles that may run at once: `PREFLIGHT_JOBS`, else the machine's CPUs.
pub fn jobs(environ: *const std.process.Environ.Map) usize {
    if (environ.get("PREFLIGHT_JOBS")) |text| {
        const count = std.fmt.parseInt(usize, text, 10) catch 0; // safe: a count that does not read leaves the CPUs to decide
        if (count != 0) return count;
    }
    return std.Thread.getCpuCount() catch 1; // safe: a machine that cannot count its CPUs compiles one at a time
}

/// Runs every command of `argvs`, at most `jobs` at once, and returns once all have ended:
/// `results[i]` is `argvs[i]`'s run.
pub fn runAll(io: std.Io, gpa: std.mem.Allocator, environ: *const std.process.Environ.Map, argvs: []const []const []const u8, limits: Limits, results: []Result) !void {
    std.debug.assert(results.len == argvs.len);
    if (argvs.len == 0) return;
    const width = @min(argvs.len, jobs(environ));
    var next: std.atomic.Value(usize) = .init(0);
    var group: std.Io.Group = .init;
    for (0..width) |_| try group.concurrent(io, worker, .{ io, gpa, argvs, limits, results, &next });
    try group.await(io);
}

/// One of the side-by-side workers: takes the next command not yet taken until none is left.
fn worker(io: std.Io, gpa: std.mem.Allocator, argvs: []const []const []const u8, limits: Limits, results: []Result, next: *std.atomic.Value(usize)) void {
    while (true) {
        const index = next.fetchAdd(1, .monotonic);
        if (index >= argvs.len) return;
        results[index] = std.process.run(gpa, io, .{ .argv = argvs[index], .stdout_limit = limits.stdout, .stderr_limit = limits.stderr });
    }
}
