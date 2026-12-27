//! Handles, checked input and error context: they compile for the portable profiles, and their
//! paired release instructions and layouts are those of hand-written code.
const std = @import("std");
const builtin = @import("builtin");
const emitted = @import("codegen.zig");
const side_by_side = @import("side_by_side.zig");
/// Every pair this check compares, by the name its exports are spelled from.
pub const names = [_][]const u8{ "handle_get", "handle_insert", "handle_remove", "handle_index", "input_parse", "context_push", "input_diagnostics", "dense_sum" };
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    // The Zig to compile with, and the directory the evidence of each compared pair goes to.
    if (args.len != 3) return error.ZigAndEvidenceDirectoryRequired;
    const dir = std.Io.Dir.cwd();
    try dir.createDirPath(init.io, ".zig-cache/handles-input");
    try dir.createDirPath(init.io, args[2]);
    const targets = [_][]const u8{ "x86_64-linux-gnu", "aarch64-linux-gnu", "x86_64-linux-musl", "x86_64-windows-gnu", "aarch64-windows-gnu", "x86_64-macos", "aarch64-macos", "x86-linux-gnu", "wasm32-freestanding", "aarch64-freestanding" };
    const modes = [_][]const u8{ "Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall" };
    // The forty builds compile side by side; each is then read in the order below.
    var argvs: [targets.len * modes.len][]const []const u8 = undefined;
    for (targets, 0..) |target, t| for (modes, 0..) |mode, m| {
        const stem = try arena.print(".zig-cache/handles-input/{s}-{s}", .{ target, mode });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ args[1], "build-obj", try arena.print("-O{s}", .{mode}), "-target", target, "-mcpu=baseline", "-fllvm", "-fstrip", "--dep", "aegis", "-Mroot=ci/safety_parity.zig", "-Maegis=src/root.zig", try arena.print("-femit-bin={s}.o", .{stem}) });
        if (paired(target, mode)) try argv.appendSlice(arena, &.{ try arena.print("-femit-llvm-ir={s}.ll", .{stem}), try arena.print("-femit-asm={s}.s", .{stem}) });
        // A macOS program reaches the system through libSystem, as a region's commit does.
        if (std.mem.endsWith(u8, target, "macos")) try argv.append(arena, "-lc");
        argvs[t * modes.len + m] = argv.items;
    };
    var results: [argvs.len]side_by_side.Result = undefined;
    try side_by_side.runAll(init.io, init.gpa, init.environ_map, &argvs, .{ .stderr = .limited(32768) }, &results);
    for (targets, 0..) |target, t| {
        for (modes, 0..) |mode, m| {
            const stem = try arena.print(".zig-cache/handles-input/{s}-{s}", .{ target, mode });
            const result = try results[t * modes.len + m];
            defer init.gpa.free(result.stdout);
            defer init.gpa.free(result.stderr);
            if (result.term != .exited or result.term.exited != 0) {
                var out = std.Io.File.stderr().writerStreaming(init.io, &.{});
                try out.interface.writeAll(result.stderr);
                return error.SafetyProfileCompilationFailed;
            }
            if (paired(target, mode)) try compare(init, target, mode, stem, args[2]);
        }
    }
    var out = std.Io.File.stdout().writerStreaming(init.io, &.{});
    try out.interface.writeAll("handles and input: 40 builds compiled; 32 Fast/Small layout/instruction pairs equal\n");
    try out.interface.flush();
}
/// Whether the build at `target` and `mode` is one whose pairs are compared: Fast and Small on
/// the two Linux GNU targets.
fn paired(target: []const u8, mode: []const u8) bool {
    return std.mem.endsWith(u8, target, "linux-gnu") and (std.mem.startsWith(u8, target, "x86_64") or std.mem.startsWith(u8, target, "aarch64")) and (std.mem.eql(u8, mode, "ReleaseFast") or std.mem.eql(u8, mode, "ReleaseSmall"));
}

fn compare(init: std.process.Init, target: []const u8, mode: []const u8, stem: []const u8, evidence_dir: []const u8) !void {
    const arena = init.arena.allocator();
    const dir = std.Io.Dir.cwd();
    const assembly = try dir.readFileAlloc(init.io, try arena.print("{s}.s", .{stem}), arena, .limited(32 * 1024 * 1024));
    const ir = try dir.readFileAlloc(init.io, try arena.print("{s}.ll", .{stem}), arena, .limited(32 * 1024 * 1024));
    const object = try dir.readFileAlloc(init.io, try arena.print("{s}.o", .{stem}), arena, .limited(32 * 1024 * 1024));
    var evidence: std.Io.Writer.Allocating = .init(arena);
    try evidence.writer.print("# {s} {s} parity: handles, input and error context\n\nZig {s}, LLVM, baseline CPU, stripped object. Every pair has identical emitted instructions (shared aliases or normalized assembly) and equal code size.\n\n", .{ target, mode, builtin.zig_version_string });
    for (names) |name| {
        const base = try emitted.exportName(arena, "baseline", name);
        const wrap = try emitted.exportName(arena, "wrapper", name);
        const bs = try emitted.symbolSize(object, base);
        const ws = try emitted.symbolSize(object, wrap);
        const ba = try emitted.assemblyAlias(arena, assembly, base);
        const wa = try emitted.assemblyAlias(arena, assembly, wrap);
        if (bs != ws or (!std.mem.eql(u8, ba, wa) and !std.mem.eql(u8, try emitted.instructions(arena, assembly, ba, target), try emitted.instructions(arena, assembly, wa, target)))) {
            var out = std.Io.File.stderr().writerStreaming(init.io, &.{});
            try out.interface.print("{s} {s} {s}: {d}/{d} bytes or instructions differ\n", .{ target, mode, name, bs, ws });
            try out.interface.flush();
            return error.SafetyAbstractionMismatch;
        }
        // Every resolving fixture must retain its required validation even in Fast/Small.
        const body = try emitted.function(arena, ir, try emitted.alias(arena, ir, wrap));
        if (std.mem.eql(u8, name, "handle_get") and std.mem.find(u8, body, "icmp") == null) return error.KeyChecksStripped;
        try evidence.writer.print("## {s}\n\nSymbols → `{s}` / `{s}`; baseline/wrapper machine code {d}/{d} bytes.\n\n```asm\n{s}```\n\n", .{ name, ba, wa, bs, ws, try emitted.instructions(arena, assembly, ba, target) });
    }
    try dir.writeFile(init.io, .{ .sub_path = try arena.print("{s}/{s}-{s}.md", .{ evidence_dir, target, mode }), .data = evidence.written() });
}
