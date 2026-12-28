//! Choice unsupported-profile and explicit-reveal/format compile contracts.
const std = @import("std");
const side_by_side = @import("side_by_side.zig");
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) return error.ZigExecutableRequired;
    const dir = std.Io.Dir.cwd();
    try dir.createDirPath(init.io, ".zig-cache/choices-negative");
    const cases = .{
        .{ "const x = c.selectInt(u9, 0, 1);", "8/16/32/64-bit" },
        .{ "_ = c; const x = s.equalInt(u9, 0, 1).declassify(\"public\");", "8/16/32/64/128-bit" },
        .{ "_ = c; const x = s.compareInt(f32, 0, 1).lt.declassify(\"public\");", "fixed-width integer" },
        .{ "const x = c.selectInt(u0, 0, 0);", "8/16/32/64-bit" },
        .{ "const x = c.selectInt(f32, 0, 1);", "fixed-width integer" },
        .{ "const x = c.declassify(\"\");", "nonempty reason" },
        .{ "const x = c.declassify(\"   \");", "nonempty reason" },
        .{ "const x: bool = c;", "expected type 'bool'" },
        .{ "const x = c.selectInt(u64, 0, 1); if (c) return 1;", "expected type 'bool'" },
        .{ "var w = std.Io.Writer.Discarding.init(&.{}); const x = w.writer.print(\"{f}\", .{c}) catch 0;", "ChoiceNotFormattable" },
    };
    // Every compile below runs side by side, so each profile check has its own file; the
    // results are then checked in the order the compiles are listed.
    var builds: std.ArrayList(Build) = .empty;
    inline for (cases, 0..) |case, i| {
        const path = try a.print(".zig-cache/choices-negative/{d}.zig", .{i});
        const code = try a.print("const std = @import(\"std\");\nconst s = @import(\"aegis\").secret;\nexport fn run(a: *const [1]u8,b: *const [1]u8) u64 {{ const c = s.equal(1,a,b); {s} std.mem.doNotOptimizeAway(x); return 0; }}\n", .{case[0]});
        try dir.writeFile(init.io, .{ .sub_path = path, .data = code });
        for ([_][]const u8{ "ReleaseSafe", "ReleaseFast" }) |mode| {
            try builds.append(a, try .init(a, args[1], path, "aarch64-linux-gnu", "baseline", mode, "-fllvm", case[1]));
        }
    }
    // Every build compiles the kernels; `Choice.audited` says whether it is one check-choices
    // inspects. Outside the list (a target, CPU, backend or mitigation level not checked) the
    // kernels compile and the flag is false.
    const unaudited = ".zig-cache/choices-negative/profile.zig";
    const body = "const s = @import(\"aegis\").secret; export fn run(a: *const [1]u8,b: *const [1]u8) u64 { return @intFromBool(s.equal(1,a,b).declassify(\"public test verdict\")); }\n";
    try dir.writeFile(init.io, .{ .sub_path = unaudited, .data = body ++ "comptime { if (s.Choice.audited) @compileError(\"unexpectedly audited\"); }\n" });
    for ([_][]const u8{ "x86-linux-musl", "wasm32-wasi", "aarch64-freestanding", "riscv64-linux-gnu" }) |target| {
        try builds.append(a, try .init(a, args[1], unaudited, target, "baseline", "ReleaseFast", "-fllvm", null));
    }
    try builds.append(a, try .init(a, args[1], unaudited, "x86_64-linux-gnu", "znver4", "ReleaseFast", "-fllvm", null));
    try builds.append(a, try .init(a, args[1], unaudited, "aarch64-macos", "apple_m3-sha3", "ReleaseFast", "-fllvm", null));
    try builds.append(a, try .init(a, args[1], unaudited, "x86_64-linux-gnu", "baseline", "Debug", "-fno-llvm", null));
    const none_path = ".zig-cache/choices-negative/profile-none.zig";
    const none = "const std = @import(\"std\"); pub const std_options: std.Options = .{.side_channels_mitigations=.none}; ";
    try dir.writeFile(init.io, .{ .sub_path = none_path, .data = none ++ body ++ "comptime { if (s.Choice.audited) @compileError(\"unexpectedly audited\"); }\n" });
    try builds.append(a, try .init(a, args[1], none_path, "aarch64-linux-gnu", "baseline", "ReleaseFast", "-fllvm", null));
    // Each listed profile is audited.
    const audited = ".zig-cache/choices-negative/profile-audited.zig";
    try dir.writeFile(init.io, .{ .sub_path = audited, .data = body ++ "comptime { if (!s.Choice.audited) @compileError(\"listed profile not audited\"); }\n" });
    for (@import("aegis").secret.audited_profiles.all) |profile| {
        try builds.append(a, try .init(a, args[1], audited, profile.target, profile.cpu, "ReleaseFast", "-fllvm", null));
    }
    const argvs = try a.alloc([]const []const u8, builds.items.len);
    for (builds.items, argvs) |build, *argv| argv.* = build.argv;
    const results = try a.alloc(side_by_side.Result, builds.items.len);
    try side_by_side.runAll(init.io, init.gpa, init.environ_map, argvs, .{ .stdout = .limited(4096), .stderr = .limited(32768) }, results);
    for (builds.items, results) |build, outcome| {
        const result = try outcome;
        defer init.gpa.free(result.stdout);
        defer init.gpa.free(result.stderr);
        if (build.message) |message| try rejected(init, build, result, message) else try accepted(init, build, result);
    }
    var out = std.Io.File.stdout().writerStreaming(init.io, &.{});
    try out.interface.writeAll("choices: compiler contracts passed (rejections, unaudited builds compile, listed builds audited)\n");
    try out.interface.flush();
}
/// One compile of the check, and the message it must be rejected with, if it must be.
const Build = struct {
    argv: []const []const u8,
    path: []const u8,
    target: []const u8,
    cpu: []const u8,
    mode: []const u8,
    backend: []const u8,
    message: ?[]const u8,

    fn init(a: std.mem.Allocator, zig: []const u8, path: []const u8, target: []const u8, cpu: []const u8, mode: []const u8, backend: []const u8, message: ?[]const u8) !Build {
        return .{
            .argv = try a.dupe([]const u8, &.{ zig, "build-obj", try a.print("-O{s}", .{mode}), "-target", target, try a.print("-mcpu={s}", .{cpu}), backend, "--dep", "aegis", try a.print("-Mroot={s}", .{path}), "-Maegis=src/root.zig", "-fno-emit-bin" }),
            .path = path,
            .target = target,
            .cpu = cpu,
            .mode = mode,
            .backend = backend,
            .message = message,
        };
    }
};
fn rejected(init: std.process.Init, build: Build, result: std.process.RunResult, message: []const u8) !void {
    if (result.term != .exited or result.term.exited == 0 or std.mem.find(u8, result.stderr, message) == null) {
        var err = std.Io.File.stderr().writerStreaming(init.io, &.{});
        try err.interface.print("{s} {s} {s} {s} exit={any} expected={s}\n", .{ build.path, build.target, build.cpu, build.mode, result.term, message });
        try err.interface.writeAll(result.stderr);
        try err.interface.flush();
        return error.ChoiceContractNotDiagnosed;
    }
}
fn accepted(init: std.process.Init, build: Build, result: std.process.RunResult) !void {
    if (result.term != .exited or result.term.exited != 0) {
        var err = std.Io.File.stderr().writerStreaming(init.io, &.{});
        try err.interface.print("{s} {s} {s} {s}: expected to compile\n", .{ build.target, build.cpu, build.mode, build.backend });
        try err.interface.writeAll(result.stderr);
        try err.interface.flush();
        return error.ChoiceProfileContract;
    }
}
