//! The builds `zig build check-choices` inspects: a target and a CPU model, each compiled
//! with the LLVM backend of Zig `zig` in every optimize mode and side-channel mitigation level.
//! `Choice.audited` is true for a build that is one of them. Pure data: no imports.

/// The Zig whose lowering check-choices inspected, as `builtin.zig_version_string` spells it: another
/// version, a development build among them, is unaudited. aegis's development build refuses a
/// `minimum_zig_version` that is not this one, so a Zig bump audits again before it moves this.
pub const zig = "0.17.1";

pub const Profile = struct {
    /// The target triple as `-target` takes it.
    target: []const u8,
    /// The CPU model as `-mcpu` takes it; "baseline" is the target's baseline.
    cpu: []const u8,
    /// The model's features that Zig `zig` takes off when it resolves `cpu`, each as `-mcpu` spells a
    /// removal: the inspected builds are without them.
    dropped: []const u8 = "",
};

/// Zig 0.17.1 resolves every Apple model without this feature, which the model itself lists.
const apple_dropped = "-fuse_aes";

pub const all = [_]Profile{
    .{ .target = "x86_64-linux-gnu", .cpu = "baseline" },
    .{ .target = "x86_64-linux-gnu", .cpu = "x86_64_v2" },
    .{ .target = "x86_64-linux-gnu", .cpu = "x86_64_v3" },
    .{ .target = "x86_64-linux-gnu", .cpu = "x86_64_v4" },
    .{ .target = "x86_64-linux-musl", .cpu = "baseline" },
    .{ .target = "aarch64-linux-gnu", .cpu = "baseline" },
    .{ .target = "aarch64-linux-gnu", .cpu = "neoverse_n1" },
    .{ .target = "aarch64-linux-gnu", .cpu = "neoverse_v2" },
    .{ .target = "x86_64-windows-gnu", .cpu = "baseline" },
    .{ .target = "aarch64-windows-gnu", .cpu = "baseline" },
    .{ .target = "x86_64-macos", .cpu = "baseline" },
    .{ .target = "aarch64-macos", .cpu = "baseline", .dropped = apple_dropped },
    .{ .target = "aarch64-macos", .cpu = "apple_m2", .dropped = apple_dropped },
    .{ .target = "aarch64-macos", .cpu = "apple_m3", .dropped = apple_dropped },
    .{ .target = "aarch64-macos", .cpu = "apple_m4", .dropped = apple_dropped },
    .{ .target = "x86_64-freebsd", .cpu = "baseline" },
    .{ .target = "x86_64-openbsd", .cpu = "baseline" },
    .{ .target = "x86_64-netbsd", .cpu = "baseline" },
    .{ .target = "x86_64-dragonfly", .cpu = "baseline" },
    .{ .target = "wasm32-freestanding", .cpu = "baseline" },
};
