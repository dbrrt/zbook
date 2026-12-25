//! Describes the fields of an args struct, and changes them from text. All values travel as text, so
//! that a URL, a form, and the protocol can carry them without knowing Zig's types.
const std = @import("std");
const protocol = @import("protocol.zig");
const Arg = protocol.Arg;

/// Lists every field of `value`. Fields of nested structs are named with dots: "author.name".
pub fn describe(arena: std.mem.Allocator, value: anytype) error{OutOfMemory}![]const Arg {
    var list: std.ArrayList(Arg) = .empty;
    try describeFields(arena, &list, "", value);
    return list.items;
}

/// Returns `base` with `settings` applied. What cannot be used is added to `refused` and skipped.
/// When a name is set twice, the last one counts.
pub fn apply(arena: std.mem.Allocator, base: anytype, settings: []const protocol.Setting, refused: *std.ArrayList(protocol.Refusal)) error{OutOfMemory}!@TypeOf(base) {
    var result = base;
    for (settings) |setting| {
        const reason = set(arena, @TypeOf(base), &result, setting.name, setting.value) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.UnknownName => "there is no argument with this name",
        } orelse continue;
        try refused.append(arena, .{ .name = setting.name, .reason = reason });
    }
    return result;
}

fn describeFields(arena: std.mem.Allocator, list: *std.ArrayList(Arg), comptime prefix: []const u8, value: anytype) error{OutOfMemory}!void {
    if (@typeInfo(@TypeOf(value)) != .@"struct") return;
    inline for (@typeInfo(@TypeOf(value)).@"struct".fields) |f| {
        const name = prefix ++ f.name;
        const field = @field(value, f.name);
        if (comptime isNested(f)) {
            try describeFields(arena, list, name ++ ".", field);
        } else {
            const Child = Unwrapped(f.type);
            const kind = comptime kindOf(f);
            try list.append(arena, .{
                .name = name,
                .type = kind,
                .optional = Child != f.type,
                .value = if (kind == .unsupported) null else if (Child == f.type) try print(arena, field) else if (field) |v| try print(arena, v) else null,
                .options = if (kind == .choice) std.meta.fieldNames(Child) else if (kind == .json) try variants(arena, Child) else &.{},
                .item = if (kind == .json) try newItem(arena, Child) else null,
                .start = if (kind == .json) try json(arena, comptime blank(Child)) else null,
                .note = if (kind == .unsupported) @typeName(f.type) else "",
            });
        }
    }
}

/// The type of the argument with this name in `Args`, if there is one.
pub fn typeOf(comptime Args: type, comptime name: []const u8) ?Arg.Type {
    if (@typeInfo(Args) != .@"struct") return null;
    for (@typeInfo(Args).@"struct".fields) |f| {
        if (isNested(f)) {
            if (std.mem.cutPrefix(u8, name, f.name ++ ".")) |rest| return typeOf(f.type, rest);
        } else if (std.mem.eql(u8, name, f.name)) return kindOf(f);
    }
    return null;
}

const Field = std.builtin.Type.StructField;

fn isNested(comptime f: Field) bool {
    return @typeInfo(f.type) == .@"struct" and !f.is_comptime;
}

fn Unwrapped(comptime T: type) type {
    return if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
}

fn kindOf(comptime f: Field) Arg.Type {
    // A dot in a name would make it look like a nested field.
    if (f.is_comptime or std.mem.indexOfScalar(u8, f.name, '.') != null) return .unsupported;
    const T = Unwrapped(f.type);
    return switch (@typeInfo(T)) {
        .bool => .boolean,
        .int => .integer,
        .float => .number,
        .@"enum" => .choice,
        else => if (T == []const u8 or T == [:0]const u8) .text else if (isJson(T, 0)) .json else .unsupported,
    };
}

/// Whether every part of `T` can be written as JSON and read back.
fn isJson(comptime T: type, comptime depth: usize) bool {
    // A type can contain itself.
    if (depth > 6) return false;
    return switch (@typeInfo(T)) {
        .bool, .int, .float => true,
        .@"enum" => |e| e.is_exhaustive,
        .optional => |o| isJson(o.child, depth + 1),
        .array => |a| isJson(a.child, depth + 1),
        .pointer => |p| p.size == .slice and p.is_const and isJson(p.child, depth + 1),
        .@"struct" => |s| for (s.fields) |f| {
            if (f.is_comptime or !isJson(f.type, depth + 1)) break false;
        } else !s.is_tuple,
        .@"union" => |u| u.tag_type != null and for (u.fields) |f| {
            if (f.type != void and !isJson(f.type, depth + 1)) break false;
        } else true,
        else => false,
    };
}

fn json(arena: std.mem.Allocator, value: anytype) error{OutOfMemory}![]const u8 {
    return std.json.Stringify.valueAlloc(arena, value, .{});
}

/// A value to begin with, as empty as `T` allows.
fn blank(comptime T: type) T {
    return switch (@typeInfo(T)) {
        .bool => false,
        .int, .float => 0,
        .@"enum" => |e| @enumFromInt(e.fields[0].value),
        .optional => null,
        .array => |a| @splat(blank(a.child)),
        .pointer => &.{},
        .@"struct" => |s| blk: {
            var result: T = undefined;
            for (s.fields) |f| @field(result, f.name) = f.defaultValue() orelse blank(f.type);
            break :blk result;
        },
        .@"union" => |u| @unionInit(T, u.fields[0].name, if (u.fields[0].type == void) {} else blank(u.fields[0].type)),
        else => comptime unreachable,
    };
}

/// For a tagged union, a value of each kind.
fn variants(arena: std.mem.Allocator, comptime T: type) error{OutOfMemory}![]const []const u8 {
    if (@typeInfo(T) != .@"union") return &.{};
    const fields = @typeInfo(T).@"union".fields;
    const list = try arena.alloc([]const u8, fields.len);
    inline for (list, fields) |*text, f| text.* = try json(arena, comptime @unionInit(T, f.name, if (f.type == void) {} else blank(f.type)));
    return list;
}

/// For a slice, what a new item starts as.
fn newItem(arena: std.mem.Allocator, comptime T: type) error{OutOfMemory}!?[]const u8 {
    return if (@typeInfo(T) == .pointer) try json(arena, comptime blank(@typeInfo(T).pointer.child)) else null;
}

fn print(arena: std.mem.Allocator, value: anytype) error{OutOfMemory}![]const u8 {
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => if (value) "true" else "false",
        .int, .float => std.fmt.allocPrint(arena, "{d}", .{value}),
        // Not @tagName: an open enum can hold a value that has no name.
        .@"enum" => |e| inline for (e.fields) |f| {
            if (@intFromEnum(value) == f.value) break f.name;
        } else std.fmt.allocPrint(arena, "{d}", .{@intFromEnum(value)}),
        else => if (@TypeOf(value) == []const u8 or @TypeOf(value) == [:0]const u8) value else json(arena, value),
    };
}

/// Returns why the text cannot be used, or null when it was.
fn set(arena: std.mem.Allocator, comptime T: type, target: *T, name: []const u8, text: ?[]const u8) error{ OutOfMemory, UnknownName }!?[]const u8 {
    if (@typeInfo(T) != .@"struct") return error.UnknownName;
    inline for (@typeInfo(T).@"struct".fields) |f| {
        if (comptime isNested(f)) {
            if (std.mem.cutPrefix(u8, name, f.name ++ ".")) |rest|
                return set(arena, f.type, &@field(target, f.name), rest, text);
        } else if (std.mem.eql(u8, name, f.name)) {
            const kind = comptime kindOf(f);
            if (kind == .unsupported) return "zbook cannot change arguments of type " ++ @typeName(f.type);
            const Child = Unwrapped(f.type);
            const given = text orelse {
                if (Child == f.type) return "this argument always has a value";
                @field(target, f.name) = null;
                return null;
            };
            @field(target, f.name) = try parse(arena, Child, kind, given) orelse return expected(Child, kind);
            return null;
        }
    }
    return error.UnknownName;
}

fn parse(arena: std.mem.Allocator, comptime T: type, comptime kind: Arg.Type, text: []const u8) error{OutOfMemory}!?T {
    switch (kind) {
        .boolean => return if (std.mem.eql(u8, text, "true")) true else if (std.mem.eql(u8, text, "false")) false else null,
        .integer => return std.fmt.parseInt(T, text, 10) catch null,
        .number => {
            const number = std.fmt.parseFloat(T, text) catch return null;
            return if (std.math.isFinite(number)) number else null;
        },
        .choice => {
            inline for (@typeInfo(T).@"enum".fields) |f| if (std.mem.eql(u8, text, f.name)) return @field(T, f.name);
            return null;
        },
        .text => return if (T == [:0]const u8) try arena.dupeZ(u8, text) else text,
        .json => return std.json.parseFromSliceLeaky(T, arena, text, .{ .allocate = .alloc_always }) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else null,
        .unsupported => comptime unreachable,
    }
}

fn expected(comptime T: type, comptime kind: Arg.Type) []const u8 {
    return comptime switch (kind) {
        .boolean => "expected true or false",
        .integer => std.fmt.comptimePrint("expected a whole number from {d} to {d}", .{ std.math.minInt(T), std.math.maxInt(T) }),
        .number => "expected a number",
        .choice => blk: {
            var list: []const u8 = "expected one of: ";
            for (std.meta.fieldNames(T), 0..) |name, i| list = list ++ (if (i == 0) "" else ", ") ++ name;
            break :blk list;
        },
        .json => "expected JSON in the form of the story's own value",
        .text, .unsupported => "expected text",
    };
}

const testing = std.testing;

const Everything = struct {
    on: bool = false,
    count: u8 = 3,
    offset: i32 = -4,
    ratio: f32 = 0.5,
    kind: enum { small, @"extra large" } = .small,
    open: enum(u8) { a = 1, _ } = @enumFromInt(9),
    label: []const u8 = "hi",
    c_label: [:0]const u8 = "c",
    subtitle: ?[]const u8 = null,
    limit: ?u8 = 7,
    author: struct { name: []const u8 = "Ada", address: struct { zip: u16 = 80 } = .{} } = .{},
    items: []const u32 = &.{4},
    maybe_author: ?struct { x: u8, note: ?[]const u8 = "n" } = null,
    shape: union(enum) { none, circle: f32, box: struct { w: u8, h: u8 = 2 } } = .none,
    rows: []const []const []const u8 = &.{ &.{ "a", "\"" }, &.{} },
    address: *const u8 = &0,
    @"a.b": bool = false,
};

test "every supported type survives a round trip, and the rest say so" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const before = try describe(arena, Everything{});
    const changes = [_]struct { []const u8, Arg.Type, ?[]const u8, ?[]const u8 }{
        .{ "on", .boolean, "false", "true" },
        .{ "count", .integer, "3", "255" },
        .{ "offset", .integer, "-4", "-2147483648" },
        .{ "ratio", .number, "0.5", "-1.25" },
        .{ "kind", .choice, "small", "extra large" },
        .{ "open", .choice, "9", "a" },
        .{ "label", .text, "hi", "" },
        .{ "c_label", .text, "c", "<\u{1F600}\n>" },
        .{ "subtitle", .text, null, "now set" },
        .{ "limit", .integer, "7", null },
        .{ "author.name", .text, "Ada", "Grace" },
        .{ "author.address.zip", .integer, "80", "81" },
        .{ "items", .json, "[4]", "[3,1,2]" },
        .{ "maybe_author", .json, null, "{\"x\":1,\"note\":null}" },
        .{ "shape", .json, "{\"none\":{}}", "{\"box\":{\"w\":1,\"h\":2}}" },
        .{ "rows", .json, "[[\"a\",\"\\\"\"],[]]", "[]" },
    };
    try testing.expectEqual(changes.len + 2, before.len);
    var settings: [changes.len]protocol.Setting = undefined;
    for (changes, &settings, before[0..changes.len]) |change, *setting, arg| {
        try testing.expectEqualStrings(change[0], arg.name);
        try testing.expectEqual(change[1], arg.type);
        try testing.expectEqualDeep(change[2], arg.value);
        setting.* = .{ .name = change[0], .value = change[3] };
    }
    var refused: std.ArrayList(protocol.Refusal) = .empty;
    const after = try describe(arena, try apply(arena, Everything{}, &settings, &refused));
    try testing.expectEqual(0, refused.items.len);
    for (changes, after[0..changes.len]) |change, arg| try testing.expectEqualDeep(change[3], arg.value);
    try testing.expectEqualStrings("0", before[12].item.?);
    try testing.expectEqualStrings("{\"x\":0,\"note\":\"n\"}", before[13].start.?);
    try testing.expectEqualStrings("{\"box\":{\"w\":0,\"h\":2}}", before[14].options[2]);
    for (before[changes.len..]) |arg| {
        try testing.expectEqual(.unsupported, arg.type);
        try testing.expect(arg.note.len > 0);
    }
}

test "what does not fit is refused with a reason and changes nothing" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const cases = [_]struct { []const u8, ?[]const u8, []const u8 }{
        .{ "on", "yes", "expected true or false" },
        .{ "count", "256", "expected a whole number from 0 to 255" },
        .{ "count", "", "expected a whole number from 0 to 255" },
        .{ "count", null, "this argument always has a value" },
        .{ "ratio", "nan", "expected a number" },
        .{ "kind", "huge", "expected one of: small, extra large" },
        .{ "items", "1", "expected JSON in the form of the story's own value" },
        .{ "items", "[1,\"x\"]", "expected JSON in the form of the story's own value" },
        .{ "shape", "{\"none\":{}} x", "expected JSON in the form of the story's own value" },
        .{ "address", "1", "zbook cannot change arguments of type *const u8" },
        .{ "author", "x", "there is no argument with this name" },
        .{ "author.nope", "x", "there is no argument with this name" },
    };
    for (cases) |case| {
        var refused: std.ArrayList(protocol.Refusal) = .empty;
        const after = try apply(state.allocator(), Everything{}, &.{.{ .name = case[0], .value = case[1] }}, &refused);
        try testing.expectEqualDeep(Everything{}, after);
        try testing.expectEqualStrings(case[2], refused.items[0].reason);
    }
}
