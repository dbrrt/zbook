//! Finds the stories declared in story files and gives each one an id, at compile time.
const std = @import("std");
const Html = @import("html.zig").Html;
const args_of = @import("args.zig");
const protocol = @import("protocol.zig");

/// Describes the component a story file is about, as `pub const meta: zbook.Meta`.
pub const Meta = struct {
    /// Where the component appears in the sidebar. Slashes make groups: "Forms/Button".
    title: []const u8,
};

/// One state of a component. `Args` is the struct its render function takes.
pub fn Story(comptime Args: type) type {
    return struct {
        pub const StoryArgs = Args;

        args: Args,
        /// Shown in the sidebar. Defaults to the declaration's name: `veryLong` becomes "Very long".
        name: ?[]const u8 = null,
        /// Replaces the file's `render` for this story.
        render: ?*const fn (*Html, Args) anyerror!void = null,
    };
}

pub const Entry = struct {
    /// Made from the title and the declaration's name only, so links survive rebuilds and moved files.
    id: []const u8,
    title: []const u8,
    name: []const u8,
    args: *const fn (std.mem.Allocator) error{OutOfMemory}![]const protocol.Arg,
    render: *const fn (*Html, Changes) anyerror!void,
};

/// What to change about a story's arguments, and where to say what could not be.
pub const Changes = struct {
    arena: std.mem.Allocator,
    settings: []const protocol.Setting = &.{},
    refused: *std.ArrayList(protocol.Refusal),
};

/// Lists every public `Story` in `files`, a tuple of imported story files, in the order declared.
pub fn index(comptime files: anytype) []const Entry {
    return comptime blk: {
        @setEvalBranchQuota(100_000_000);
        var entries: []const Entry = &.{};
        for (files) |File| entries = entries ++ fileEntries(File);
        rejectDuplicates(entries);
        break :blk entries;
    };
}

fn fileEntries(comptime File: type) []const Entry {
    if (!@hasDecl(File, "meta")) @compileError(@typeName(File) ++ ": add `pub const meta: zbook.Meta = .{ .title = \"...\" };`");
    const meta: Meta = File.meta;
    var parts = std.mem.splitScalar(u8, meta.title, '/');
    while (parts.next()) |part| if (std.mem.trim(u8, part, " ").len == 0)
        @compileError(@typeName(File) ++ ": the title \"" ++ meta.title ++ "\" has an empty part");
    const component = slug(meta.title);
    if (component.len == 0) @compileError(@typeName(File) ++ ": the title \"" ++ meta.title ++ "\" needs an ASCII letter or digit, to make an id");

    var entries: []const Entry = &.{};
    for (@typeInfo(File).@"struct".decls) |decl| {
        const value = @field(File, decl.name);
        if (!isStory(@TypeOf(value))) continue;
        const own = slug(decl.name);
        if (own.len == 0) @compileError(@typeName(File) ++ ": the story name \"" ++ decl.name ++ "\" needs an ASCII letter or digit, to make an id");
        entries = entries ++ &[_]Entry{.{
            .id = component ++ "--" ++ own,
            .title = meta.title,
            .name = value.name orelse words(decl.name),
            .args = &struct {
                fn describe(arena: std.mem.Allocator) error{OutOfMemory}![]const protocol.Arg {
                    return args_of.describe(arena, value.args);
                }
            }.describe,
            .render = renderer(File, decl.name),
        }};
    }
    if (entries.len == 0) @compileError(@typeName(File) ++ ": no stories found; declare one as `pub const name: zbook.Story(Args) = .{ .args = .{} };`");
    return entries;
}

fn isStory(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "StoryArgs") and T == Story(T.StoryArgs);
}

fn renderer(comptime File: type, comptime name: []const u8) *const fn (*Html, Changes) anyerror!void {
    const story = @field(File, name);
    if (story.render == null and !@hasDecl(File, "render"))
        @compileError(@typeName(File) ++ ": \"" ++ name ++ "\" has nothing to render; add `pub fn render(h: *zbook.Html, args: Args) !void`");
    return &struct {
        fn call(h: *Html, changes: Changes) anyerror!void {
            const args = try args_of.apply(changes.arena, story.args, changes.settings, changes.refused);
            return if (comptime story.render) |own| own(h, args) else File.render(h, args);
        }
    }.call;
}

fn rejectDuplicates(comptime entries: []const Entry) void {
    var sorted = entries[0..entries.len].*;
    std.mem.sort(Entry, &sorted, {}, struct {
        fn less(_: void, a: Entry, b: Entry) bool {
            return std.mem.lessThan(u8, a.id, b.id);
        }
    }.less);
    for (sorted[0..sorted.len -| 1], sorted[@min(1, sorted.len)..]) |a, b| if (std.mem.eql(u8, a.id, b.id))
        @compileError("duplicate story id \"" ++ a.id ++ "\": used by \"" ++ a.title ++ " / " ++ a.name ++ "\" and \"" ++ b.title ++ " / " ++ b.name ++ "\"");
}

/// "Forms/Date Picker" and "datePicker" become "forms-date-picker" and "date-picker".
fn slug(comptime name: []const u8) []const u8 {
    var out: []const u8 = "";
    var gap = false;
    for (name, 0..) |c, i| {
        if (std.ascii.isUpper(c) and i > 0 and std.ascii.isLower(name[i - 1])) gap = true;
        if (!std.ascii.isAlphanumeric(c)) {
            gap = true;
            continue;
        }
        if (gap and out.len > 0) out = out ++ "-";
        gap = false;
        out = out ++ [_]u8{std.ascii.toLower(c)};
    }
    return out;
}

/// "veryLong" and "very_long" become "Very long".
fn words(comptime name: []const u8) []const u8 {
    const lower = slug(name);
    var out = lower[0..lower.len].*;
    std.mem.replaceScalar(u8, &out, '-', ' ');
    out[0] = std.ascii.toUpper(out[0]);
    const final = out;
    return &final;
}

const testing = std.testing;

const button = struct {
    pub const meta: Meta = .{ .title = "Forms/Date Picker" };
    pub const Args = struct { label: []const u8 = "Go" };
    pub const helper = 3;
    const hidden: Story(Args) = .{ .args = .{} };

    pub fn render(h: *Html, args: Args) !void {
        try h.element("b", .{}, args.label);
    }
    fn italic(h: *Html, args: Args) !void {
        try h.element("i", .{}, args.label);
    }
    pub const plain: Story(Args) = .{ .args = .{} };
    pub const veryLong: Story(Args) = .{ .args = .{ .label = "Long" }, .render = italic };
    pub const @"2nd": Story(Args) = .{ .args = .{}, .name = "Second" };
};

test "index lists public stories with stable ids" {
    const entries = index(.{button});
    try testing.expectEqual(3, entries.len);
    try testing.expectEqualStrings("forms-date-picker--plain", entries[0].id);
    try testing.expectEqualStrings("Plain", entries[0].name);
    try testing.expectEqualStrings("forms-date-picker--very-long", entries[1].id);
    try testing.expectEqualStrings("Very long", entries[1].name);
    try testing.expectEqualStrings("forms-date-picker--2nd", entries[2].id);
    try testing.expectEqualStrings("Second", entries[2].name);
}

test "a story renders with its args, or its own render function" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var h: Html = .init(&out.writer);
    var refused: std.ArrayList(protocol.Refusal) = .empty;
    for (index(.{button})) |entry| try entry.render(&h, .{ .arena = testing.allocator, .refused = &refused });
    try testing.expectEqualStrings("<b>Go</b><i>Long</i><b>Go</b>", out.written());
}

test "no files give an empty index" {
    try testing.expectEqual(0, index(.{}).len);
}
