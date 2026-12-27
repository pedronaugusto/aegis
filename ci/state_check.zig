//! Typestate intended-reason compile rejections; the mode matrix is ci/modes.zig's. The build
//! passes the Zig the rejections compile with; it compiles the portable profiles too.
const std = @import("std");
const side_by_side = @import("side_by_side.zig");

const Run = struct { gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map, zig: []const u8 };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) return error.ZigExecutableRequired;
    const run: Run = .{ .gpa = init.gpa, .arena = arena, .io = init.io, .environ = init.environ_map, .zig = args[1] };
    try rejections(run);
    var out = std.Io.File.stdout().writerStreaming(init.io, &.{});
    try out.interface.writeAll("state: 19 compiler rejections passed\n");
    try out.interface.flush();
}

const prologue =
    \\const std = @import("std");
    \\const a = @import("aegis");
    \\const Link = a.state.Machine(enum { idle, open, closed }, enum { dial, close, drop }, .{
    \\    .initial = .idle,
    \\    .terminal = &.{.closed},
    \\    .edges = &.{
    \\        .{ .from = .idle, .on = .dial, .to = .open },
    \\        .{ .from = .open, .on = .close, .to = .closed },
    \\    },
    \\});
    \\export fn run() void { checked() catch {}; }
    \\fn checked() !void {
    \\
;

fn rejections(run: Run) !void {
    const cases = .{
        .{ "const M = a.state.Machine(enum { x, y }, enum { e }, .{ .initial = .x, .edges = &.{ .{ .from = .x, .on = .e, .to = .y }, .{ .from = .x, .on = .e, .to = .x } } }); _ = M;", "duplicate edge from .x on .e" },
        .{ "const M = a.state.Machine(enum { x, y }, enum { e }, .{ .initial = .x, .terminal = &.{.y}, .edges = &.{ .{ .from = .x, .on = .e, .to = .y }, .{ .from = .y, .on = .e, .to = .x } } }); _ = M;", "terminal state .y has an edge out" },
        .{ "const M = a.state.Machine(enum { x, y }, enum { e }, .{ .initial = .x, .edges = &.{.{ .from = .x, .on = .e, .to = .y }} }); _ = M;", "state .y has no edge out and is not terminal" },
        .{ "const M = a.state.Machine(enum { x, y, z }, enum { e }, .{ .initial = .x, .terminal = &.{.y}, .edges = &.{ .{ .from = .x, .on = .e, .to = .y }, .{ .from = .z, .on = .e, .to = .z } } }); _ = M;", "state .z is not reachable from .x" },
        .{ "const M = a.state.Machine(enum { x, y }, enum { e }, .{ .initial = .x, .terminal = &.{ .x, .y }, .edges = &.{} }); _ = M;", "the initial state .x is terminal" },
        .{ "const M = a.state.Machine(enum { x, y }, enum { e }, .{ .initial = .x, .terminal = &.{ .y, .y }, .edges = &.{.{ .from = .x, .on = .e, .to = .y }} }); _ = M;", "terminal state .y is listed twice" },
        .{ "const M = a.state.Machine(u8, enum { e }, .{ .initial = 0, .edges = &.{} }); _ = M;", "the states must be an exhaustive enum" },
        .{ "const M = a.state.Machine(enum { x }, enum(u8) { e, _ }, .{ .initial = .x, .edges = &.{} }); _ = M;", "the events must be an exhaustive enum" },
        .{ "var s = Link.At(.idle, u8).init(1); var d: Link.At(.open, u8) = undefined; s.transition(.close, &d);", "no edge from .idle on .close" },
        .{ "var s = Link.At(.idle, u8).init(1); var d: Link.At(.closed, u8) = undefined; s.transition(.dial, &d);", "expected type" },
        .{ "var s = Link.At(.idle, u8).init(1); var d: Link.At(.closed, u8) = undefined; try s.transitionPrepared(.dial, &d, {}, struct { fn f(_: void, _: *u8, _: *u8) error{No}!void {} }.f);", "pointer to the stage at .open" },
        .{ "var s = Link.At(.idle, u8).init(1); var out: u8 = undefined; s.take(&out);", "a payload is taken from a terminal stage; .idle is not terminal" },
        .{ "var s = Link.At(.open, u8).init(1); _ = &s;", "only the initial stage is constructed" },
        .{ "var s = Link.At(.idle, u8).init(1); var d: Link.At(.open, u8) = undefined; try s.transitionPrepared(.dial, &d, {}, struct { fn f(_: void, _: *u8, _: *u8) u8 { return 0; } }.f);", "a state preparation returns void or an error union of void" },
        .{ "const Other = a.state.Machine(enum { idle, open }, enum { dial }, .{ .initial = .idle, .terminal = &.{.open}, .edges = &.{.{ .from = .idle, .on = .dial, .to = .open }} }); var s = Link.At(.idle, u8).init(1); var d: Other.At(.open, u8) = undefined; s.transition(.dial, &d);", "expected type" },
        .{ "var r = Link.Runtime(u8).init(1); _ = try r.step(.nonsense);", "no member named 'nonsense'" },
        .{ "const C = Link.Carrying(u8); _ = C;", "a carrying machine's value is a tagged union whose tag is the machine's state" },
        .{ "const C = Link.Carrying(union(enum) { idle: u8, open: u8, closed }); _ = C;", "a carrying machine's union is tagged by the machine's state" },
        .{ "const U = union(Link.State) { idle: u8, open: u16, closed }; var c = Link.Carrying(U).init(1); _ = try c.step(.dial, .{ .open = 2 }, {}, struct { fn f(_: u8, _: *U) void {} }.f);", "expected type" },
    };
    try std.Io.Dir.cwd().createDirPath(run.io, ".zig-cache/state/negative");
    const modes = [_][]const u8{ "ReleaseSafe", "ReleaseFast", "ReleaseSmall" };
    // Every case compiles in each mode side by side; each is then checked in the order below.
    var argvs: [cases.len * modes.len][]const []const u8 = undefined;
    inline for (cases, 0..) |case, i| {
        const path = try run.arena.print(".zig-cache/state/negative/{d}.zig", .{i});
        try std.Io.Dir.cwd().writeFile(run.io, .{ .sub_path = path, .data = try run.arena.print("{s}    {s}\n}}\n", .{ prologue, case[0] }) });
        for (modes, 0..) |mode, m| argvs[i * modes.len + m] = try run.arena.dupe([]const u8, &.{ run.zig, "build-obj", try run.arena.print("-O{s}", .{mode}), "--dep", "aegis", try run.arena.print("-Mroot={s}", .{path}), "-Maegis=src/root.zig", "-fno-emit-bin" });
    }
    var results: [argvs.len]side_by_side.Result = undefined;
    try side_by_side.runAll(run.io, run.gpa, run.environ, &argvs, .{ .stderr = .limited(32768) }, &results);
    inline for (cases, 0..) |case, i| {
        for (modes, 0..) |mode, m| {
            const result = try results[i * modes.len + m];
            defer run.gpa.free(result.stdout);
            defer run.gpa.free(result.stderr);
            if (result.term != .exited or result.term.exited == 0 or std.mem.find(u8, result.stderr, case[1]) == null) {
                var out = std.Io.File.stderr().writerStreaming(run.io, &.{});
                try out.interface.print("state negative {d} {s}: expected {s}\n{s}", .{ i, mode, case[1], result.stderr });
                try out.interface.flush();
                return error.StateContractNotDiagnosed;
            }
        }
    }
}
