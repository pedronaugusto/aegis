//! Boundary marker and parser adaptation; parsing conveys no authority or ownership.
const std = @import("std");
fn View(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .pointer => |p| blk: {
            var attrs = p.attrs;
            attrs.@"const" = true;
            break :blk @Pointer(p.size, attrs, p.child, p.sentinel());
        },
        else => T,
    };
}
fn nonowning(comptime T: type) void {
    switch (@typeInfo(T)) {
        .@"struct" => |s| {
            if (@hasDecl(T, "deinit") or @hasDecl(T, "moveInto")) @compileError("Untrusted requires nonowning by-value input; borrow an owner explicitly");
            for (s.field_names) |field| nonowning(@FieldType(T, field));
        },
        .@"union" => |u| {
            if (@hasDecl(T, "deinit") or @hasDecl(T, "moveInto")) @compileError("Untrusted requires nonowning by-value input");
            for (u.field_names) |field| nonowning(@FieldType(T, field));
        },
        .array => |a| nonowning(a.child),
        .optional => |o| nonowning(o.child),
        .error_union => |e| nonowning(e.payload),
        else => {},
    }
}
pub fn Untrusted(comptime T: type) type {
    comptime nonowning(T);
    return struct {
        const Self = @This();
        pub const aegis_untrusted = true;
        aegis_value: View(T),
        pub fn init(value: T) Self {
            return .{ .aegis_value = value };
        }
        pub inline fn readForParse(self: Self) View(T) {
            return self.aegis_value;
        }
        pub inline fn parse(self: Self, context: anytype, comptime parser: anytype) Result(parser) {
            return parser(context, self.readForParse());
        }
        fn Result(comptime parser: anytype) type {
            const info = @typeInfo(@TypeOf(parser));
            if (info != .@"fn" or info.@"fn".return_type == null) @compileError("Untrusted parser requires an explicit named error union and refined result");
            const R = info.@"fn".return_type.?;
            if (@typeInfo(R) != .error_union) @compileError("Untrusted parser requires an explicit named error union and refined result");
            const e = @typeInfo(R).error_union;
            if (e.error_set == anyerror or e.payload == bool or e.payload == Self or e.payload == T or e.payload == View(T) or e.payload == void)
                @compileError("Untrusted parser must return a distinct refined result with a named error set");
            switch (@typeInfo(e.payload)) {
                .@"struct", .@"union", .@"enum", .@"opaque" => if (@hasDecl(e.payload, "aegis_untrusted")) @compileError("Untrusted parser must return a distinct refined result"),
                else => {},
            }
            return R;
        }
    };
}

/// What a check made once goes on holding for: no owner, whose value is taken out of it, and no pointer
/// the value could be changed through.
fn frozen(comptime T: type) void {
    switch (@typeInfo(T)) {
        .pointer => |p| if (!p.attrs.@"const" or p.attrs.@"volatile") @compileError("Refined checks its value once, and " ++ @typeName(T) ++ " could change it afterwards: hold a pointer to const"),
        .@"struct" => |s| {
            if (@hasDecl(T, "deinit") or @hasDecl(T, "moveInto")) @compileError("Refined holds no owner: refine what " ++ @typeName(T) ++ " lends");
            for (s.field_names) |field| frozen(@FieldType(T, field));
        },
        .@"union" => |u| {
            if (@hasDecl(T, "deinit") or @hasDecl(T, "moveInto")) @compileError("Refined holds no owner: refine what " ++ @typeName(T) ++ " lends");
            for (u.field_names) |field| frozen(@FieldType(T, field));
        },
        .array => |a| frozen(a.child),
        .optional => |o| frozen(o.child),
        .error_union => |e| frozen(e.payload),
        else => {},
    }
}

/// A `T` for which `holds` was true: `Refined([]const u8, std.unicode.utf8ValidateSlice)` is text known
/// to be UTF-8. Checked once at run time, by `init`, or at compile time, by `literal`; the size of a `T`.
/// `holds` is part of the type and depends on nothing but the value. For a range of an integer,
/// `int.Ranged`.
///
/// A `T` with a mutable pointer in it does not compile, nor one that owns something. Memory seen through a
/// pointer to const is still its owner's to leave unchanged while this is used.
pub fn Refined(comptime T: type, comptime holds: fn (T) bool) type {
    comptime frozen(T);
    return struct {
        const Self = @This();
        /// The type of the value checked.
        pub const Value = T;
        /// Private: use init and get.
        aegis_value: T,
        pub const InitError = error{Refused};
        /// `Refused` for a value `holds` is false for.
        pub fn init(value: T) InitError!Self {
            if (!holds(value)) return error.Refused;
            return .{ .aegis_value = value };
        }
        /// A value known at compile time, checked there: one `holds` is false for does not compile.
        pub fn literal(comptime value: T) Self {
            comptime if (!holds(value)) @compileError("the literal is refused by the predicate of " ++ @typeName(Self));
            return .{ .aegis_value = value };
        }
        /// `init` in the shape `Untrusted.parse` calls: `untrusted.parse({}, Name.parse)`.
        pub fn parse(_: void, value: T) InitError!Self {
            return init(value);
        }
        pub fn get(self: Self) T {
            return self.aegis_value;
        }
    };
}

/// A slice with at least one item, so its first is there to read.
pub fn NonEmpty(comptime Item: type) type {
    return Refined([]const Item, struct {
        fn holds(items: []const Item) bool {
            return items.len != 0;
        }
    }.holds);
}

/// A float that is a number: no NaN and no infinity, so any two of them have an order.
pub fn Finite(comptime Float: type) type {
    if (@typeInfo(Float) != .float) @compileError("Finite takes a float type, not " ++ @typeName(Float));
    return Refined(Float, struct {
        fn holds(value: Float) bool {
            return std.math.isFinite(value);
        }
    }.holds);
}
