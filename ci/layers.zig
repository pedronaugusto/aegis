const gantry = @import("gantry");
pub const layers: []const gantry.rules.Layer = &.{
    .{ .name = "base", .patterns = &.{ "src/scalar.zig", "src/int.zig", "src/id.zig", "src/units.zig", "src/assert.zig", "src/Atomic.zig", "src/park.zig", "src/move.zig", "src/measure.zig", "src/points.zig", "src/view.zig", "src/pages.zig" } },
    .{ .name = "secret", .patterns = &.{ "src/secret.zig", "src/secret/**" } },
    .{ .name = "sync", .patterns = &.{ "src/Guarded.zig", "src/SpinRwGuarded.zig", "src/sync.zig", "src/BlockingGuarded.zig", "src/RwGuarded.zig", "src/Condition.zig", "src/Confined.zig", "src/Once.zig", "src/Lazy.zig", "src/Signal.zig", "src/Pulse.zig", "src/Barrier.zig", "src/Shared.zig", "src/interior.zig", "src/Order.zig" } },
    .{ .name = "boundary", .patterns = &.{ "src/input.zig", "src/err.zig", "src/io.zig" } },
    .{ .name = "bounded and ownership", .patterns = &.{ "src/bounded.zig", "src/bounded/**", "src/own.zig" } },
    .{ .name = "regions", .patterns = &.{"src/Region.zig"} },
    .{ .name = "flat", .patterns = &.{ "src/flat.zig", "src/flat/**" } },
    .{ .name = "parts", .patterns = &.{"src/parts.zig"} },
    .{ .name = "handles", .patterns = &.{ "src/handle.zig", "src/handle/**" } },
    .{ .name = "state", .patterns = &.{ "src/state.zig", "src/state/**" } },
    .{ .name = "lifetimes", .patterns = &.{ "src/scope.zig", "src/scope/**" } },
    .{ .name = "public", .patterns = &.{"src/root.zig"} },
};
pub const required = [_][]const u8{ "src/root.zig", "src/secret.zig", "src/secret/inline.zig", "src/secret/SecretBytes.zig", "src/Guarded.zig", "src/secret/value.zig", "src/scalar.zig", "src/int.zig", "src/id.zig", "src/assert.zig", "src/tests.zig" };
pub const entries: []const []const u8 = &.{"src/root.zig"};
pub const modules: []const gantry.NamedModule = &.{ .{ .name = "shakedown", .path = "" }, .{ .name = "material", .path = "" } };
const leaf = [_]gantry.rules.ReferenceRule{.{ .name = "std-only leaf", .unresolved_only = true, .except_targets = &.{ "std", "builtin", "shakedown", "material" } }};
pub const references: []const gantry.rules.ReferenceRule = &leaf;
