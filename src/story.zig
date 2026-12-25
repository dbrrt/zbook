//! Finds the stories declared in story files and gives each one an id, at compile time.
const std = @import("std");
const Html = @import("html.zig").Html;
const args_of = @import("args.zig");
const protocol = @import("protocol.zig");

/// Describes the component a story file is about, as `pub const meta: zbook.Meta`.
pub const Meta = struct {
    /// Where the component appears in the sidebar. Slashes make groups: "Forms/Button".
    title: []const u8,
    /// Wrapped around every story in the file, inside the project's.
    decorators: []const Decorator = &.{},
    canvas: Canvas = .{},
    /// For finding stories: the search "tag:stable" lists those with the tag "stable".
    tags: []const []const u8 = &.{},
    /// Browser events to log, such as "click" or "keydown".
    actions: []const []const u8 = &.{ "click", "input", "submit" },
    /// Rules of accessibility that these stories break on purpose, such as "contrast".
    ignored_rules: []const []const u8 = &.{},
};

/// How zbook first shows a story. The toolbar can change it. A story's own settings replace its file's.
pub const Canvas = struct {
    /// In CSS pixels.
    size: ?struct { width: u16, height: u16 } = null,
    background: ?enum { light, dark, checkered } = null,
};

/// Writes something around a story: `try h.open(...); try scene.story(h); try h.close(...);`. The first
/// decorator in a list is the outermost.
pub const Decorator = *const fn (h: *Html, scene: Scene) anyerror!void;

/// What a decorator is wrapped around.
pub const Scene = struct {
    globals: []const protocol.Setting,
    rest: []const Decorator,
    inner: *const anyopaque,
    renderInner: *const fn (*const anyopaque, *Html) anyerror!void,

    /// Writes the story, with any decorators further in.
    pub fn story(s: Scene, h: *Html) anyerror!void {
        if (s.rest.len == 0) return s.renderInner(s.inner, h);
        var next = s;
        next.rest = s.rest[1..];
        return s.rest[0](h, next);
    }

    /// The chosen option of a global that the project declares.
    pub fn global(s: Scene, name: []const u8) error{UnknownGlobal}![]const u8 {
        for (s.globals) |g| if (std.mem.eql(u8, g.name, name)) return g.value.?;
        return error.UnknownGlobal;
    }
};

pub const Global = protocol.Global;

/// One state of a component. `Args` is the struct its render function takes.
pub fn Story(comptime Args: type) type {
    return struct {
        pub const StoryArgs = Args;

        args: Args,
        /// Shown in the sidebar. Defaults to the declaration's name: `veryLong` becomes "Very long".
        name: ?[]const u8 = null,
        /// Replaces the file's `render` for this story.
        render: ?*const fn (*Html, Args) anyerror!void = null,
        /// Wrapped around this story only, inside the file's.
        decorators: []const Decorator = &.{},
        canvas: Canvas = .{},
        /// Added to the file's.
        tags: []const []const u8 = &.{},
        /// Replaces the file's.
        actions: ?[]const []const u8 = null,
        /// Done in order by `zbook test` in a browser, and by the Steps panel.
        steps: []const protocol.Step = &.{},
        screenshot: protocol.Screenshot = .{},
        /// Added to the file's.
        ignored_rules: []const []const u8 = &.{},
    };
}

pub const Entry = struct {
    /// Made from the title and the declaration's name only, so links survive rebuilds and moved files.
    id: []const u8,
    title: []const u8,
    name: []const u8,
    tags: []const []const u8,
    actions: []const []const u8,
    steps: []const protocol.Step,
    screenshot: protocol.Screenshot,
    ignored_rules: []const []const u8,
    origin: protocol.Origin,
    canvas: []const protocol.Setting,
    args: *const fn (std.mem.Allocator) error{OutOfMemory}![]const protocol.Arg,
    render: *const fn (*Html, Changes) anyerror!void,
};

/// What to change about a story's arguments, and where to say what could not be.
pub const Changes = struct {
    arena: std.mem.Allocator,
    args: []const protocol.Setting = &.{},
    /// A value for every global the project declares.
    globals: []const protocol.Setting = &.{},
    refused: *std.ArrayList(protocol.Refusal),
};

/// The globals of `Project`, an imported file that may declare `globals` and `decorators` for all stories.
pub fn globals(comptime Project: type) []const Global {
    return comptime blk: {
        const list: []const Global = if (@hasDecl(Project, "globals")) Project.globals else &.{};
        for (list, 0..) |g, i| {
            if (g.name.len == 0 or g.options.len == 0) @compileError("a global needs a name and at least one option");
            for (list[0..i]) |other| if (std.mem.eql(u8, g.name, other.name)) @compileError("the global \"" ++ g.name ++ "\" is declared twice");
        }
        break :blk list;
    };
}

/// Lists every public `Story` in `files`, a tuple of imported story files, in the order declared.
pub fn index(comptime Project: type, comptime files: anytype) []const Entry {
    return comptime blk: {
        @setEvalBranchQuota(100_000_000);
        var entries: []const Entry = &.{};
        for (files) |File| entries = entries ++ fileEntries(Project, File);
        rejectDuplicates(entries);
        break :blk entries;
    };
}

fn fileEntries(comptime Project: type, comptime File: type) []const Entry {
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
            .tags = checkedTags(meta.tags ++ value.tags),
            .actions = value.actions orelse meta.actions,
            .steps = value.steps,
            .screenshot = value.screenshot,
            .ignored_rules = meta.ignored_rules ++ value.ignored_rules,
            .origin = .{ .file = @typeName(File), .declaration = decl.name, .args = @typeName(@TypeOf(value.args)) },
            .canvas = canvasSettings(meta.canvas, value.canvas),
            .args = &struct {
                fn describe(arena: std.mem.Allocator) error{OutOfMemory}![]const protocol.Arg {
                    return args_of.describe(arena, value.args);
                }
            }.describe,
            .render = renderer(Project, File, decl.name),
        }};
    }
    if (entries.len == 0) @compileError(@typeName(File) ++ ": no stories found; declare one as `pub const name: zbook.Story(Args) = .{ .args = .{} };`");
    return entries;
}

fn checkedTags(comptime tags: []const []const u8) []const []const u8 {
    for (tags) |tag| if (tag.len == 0 or std.mem.indexOfAny(u8, tag, " \t\n") != null) @compileError("the tag \"" ++ tag ++ "\" must be one word");
    return tags;
}

fn canvasSettings(comptime file: Canvas, comptime own: Canvas) []const protocol.Setting {
    var list: []const protocol.Setting = &.{};
    const size = if (own.size != null) own.size else file.size;
    if (size) |s| {
        if (s.width == 0 or s.height == 0) @compileError("a canvas needs a width and a height");
        list = list ++ &[_]protocol.Setting{.{ .name = "size", .value = std.fmt.comptimePrint("{d}x{d}", .{ s.width, s.height }) }};
    }
    const background = if (own.background != null) own.background else file.background;
    if (background) |b| list = list ++ &[_]protocol.Setting{.{ .name = "background", .value = @tagName(b) }};
    return list;
}

fn isStory(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "StoryArgs") and T == Story(T.StoryArgs);
}

fn renderer(comptime Project: type, comptime File: type, comptime name: []const u8) *const fn (*Html, Changes) anyerror!void {
    const story = @field(File, name);
    if (story.render == null and !@hasDecl(File, "render"))
        @compileError(@typeName(File) ++ ": \"" ++ name ++ "\" has nothing to render; add `pub fn render(h: *zbook.Html, args: Args) !void`");
    const outer: []const Decorator = if (@hasDecl(Project, "decorators")) Project.decorators else &.{};
    const meta: Meta = File.meta;
    const Args = @TypeOf(story).StoryArgs;
    return &struct {
        const decorators = outer ++ meta.decorators ++ story.decorators;

        fn call(h: *Html, changes: Changes) anyerror!void {
            const args = try args_of.apply(changes.arena, story.args, changes.args, changes.refused);
            const scene: Scene = .{ .globals = changes.globals, .rest = decorators, .inner = &args, .renderInner = inner };
            return scene.story(h);
        }
        fn inner(context: *const anyopaque, h: *Html) anyerror!void {
            const args: *const Args = @ptrCast(@alignCast(context));
            return if (comptime story.render) |own| own(h, args.*) else File.render(h, args.*);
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
    const entries = index(struct {}, .{button});
    try testing.expectEqual(3, entries.len);
    try testing.expectEqualStrings("forms-date-picker--plain", entries[0].id);
    try testing.expectEqualStrings("Plain", entries[0].name);
    try testing.expectEqualStrings("forms-date-picker--very-long", entries[1].id);
    try testing.expectEqualStrings("Very long", entries[1].name);
    try testing.expectEqualStrings("forms-date-picker--2nd", entries[2].id);
    try testing.expectEqualStrings("Second", entries[2].name);
}

test "a story's canvas replaces its file's, one setting at a time" {
    const file: Canvas = .{ .size = .{ .width = 390, .height = 844 }, .background = .dark };
    const both = comptime canvasSettings(file, .{ .background = .light });
    try testing.expectEqualStrings("390x844", both[0].value.?);
    try testing.expectEqualStrings("light", both[1].value.?);
    try testing.expectEqual(0, (comptime canvasSettings(.{}, .{})).len);
}

test "a story renders with its args, or its own render function" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var h: Html = .init(&out.writer);
    var refused: std.ArrayList(protocol.Refusal) = .empty;
    for (index(struct {}, .{button})) |entry| try entry.render(&h, .{ .arena = testing.allocator, .refused = &refused });
    try testing.expectEqualStrings("<b>Go</b><i>Long</i><b>Go</b>", out.written());
}

test "no files give an empty index" {
    try testing.expectEqual(0, index(struct {}, .{}).len);
}

test "decorators nest from project to file to story" {
    const wrap = struct {
        fn in(comptime tag: []const u8) Decorator {
            return &struct {
                fn decorate(h: *Html, scene: Scene) !void {
                    try h.open(tag, .{ .@"data-theme" = try scene.global("theme") });
                    try scene.story(h);
                    try h.close(tag);
                }
            }.decorate;
        }
        fn twice(h: *Html, scene: Scene) !void {
            try scene.story(h);
            try scene.story(h);
        }
        fn asks(_: *Html, scene: Scene) !void {
            _ = try scene.global("nope");
        }
    };
    const Args = struct { word: []const u8 = "x" };
    const project = struct {
        pub const globals: []const Global = &.{.{ .name = "theme", .options = &.{ "light", "dark" } }};
        pub const decorators: []const Decorator = &.{ wrap.in("main"), wrap.in("section") };
    };
    const file = struct {
        pub const meta: Meta = .{ .title = "A", .decorators = &.{wrap.in("div")} };
        pub fn render(h: *Html, args: Args) !void {
            try h.text(args.word);
        }
        pub const one: Story(Args) = .{ .args = .{}, .decorators = &.{ wrap.in("p"), wrap.twice } };
        pub const bad: Story(Args) = .{ .args = .{}, .decorators = &.{wrap.asks} };
    };
    try testing.expectEqualStrings("theme", globals(project)[0].name);
    try testing.expectEqual(0, globals(struct {}).len);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var h: Html = .init(&out.writer);
    var refused: std.ArrayList(protocol.Refusal) = .empty;
    const entries = index(project, .{file});
    const changes: Changes = .{
        .arena = testing.allocator,
        .args = &.{.{ .name = "word", .value = "y" }},
        .globals = &.{.{ .name = "theme", .value = "dark" }},
        .refused = &refused,
    };
    try entries[0].render(&h, changes);
    try testing.expectEqualStrings("<main data-theme=\"dark\"><section data-theme=\"dark\"><div data-theme=\"dark\">" ++
        "<p data-theme=\"dark\">yy</p></div></section></main>", out.written());
    try testing.expectError(error.UnknownGlobal, entries[1].render(&h, changes));
}
