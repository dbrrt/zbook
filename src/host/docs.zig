//! Reads what the compiler does not keep: doc comments and source code. Zig names types after the files
//! and declarations they come from, and a renderer passes those names along.
const std = @import("std");
const protocol = @import("zbook").protocol;
const site = @import("site");
const Renderer = @import("Renderer.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;

/// Asks a renderer for its index, and describes and checks it.
pub fn load(arena: std.mem.Allocator, renderer: *Renderer) error{OutOfMemory}!union(enum) { index: protocol.Index, problem: []const u8 } {
    const index = switch (try renderer.ask(arena, .{ .list = .{} })) {
        .answer => |answer| switch (answer) {
            .index => |index| try describe(arena, index),
            .failure => |f| return .{ .problem = f.message },
            else => return .{ .problem = Renderer.explain(error.BadAnswer) },
        },
        .problem => |p| return .{ .problem = try std.fmt.allocPrint(arena, "{s}\n{s}", .{ Renderer.explain(p.cause), p.output }) },
    };
    return if (try missingStory(arena, index)) |message| .{ .problem = message } else .{ .index = index };
}

/// Returns `index` with its stories in the order of the sidebar and with their descriptions and source.
/// The sources themselves are left out.
pub fn describe(arena: std.mem.Allocator, index: protocol.Index) error{OutOfMemory}!protocol.Index {
    var result = index;
    result.sources = &.{};
    const stories = try arena.dupe(protocol.StoryInfo, index.stories);
    std.mem.sort(protocol.StoryInfo, stories, {}, site.manager.lessThan);
    var files: Files = .{ .arena = arena, .sources = index.sources };
    for (stories) |*s| if (s.origin) |origin| {
        s.origin = null;
        const file = try files.named(origin.file) orelse continue;
        if (find(file.tree, file.tree.rootDecls(), origin.declaration)) |node| {
            s.source = file.source(node);
            s.description = try file.comment(arena, file.tree.firstToken(node));
        }
        if (find(file.tree, file.tree.rootDecls(), "meta")) |node| s.about = try file.comment(arena, file.tree.firstToken(node));
        if (s.about.len == 0) s.about = try file.header(arena);
        const args = try arena.dupe(protocol.Arg, s.args);
        for (args) |*arg| if (try files.field(origin.args, arg.name)) |found| {
            const f = found.field;
            const tree = found.file.tree;
            arg.description = try found.file.comment(arena, f.firstToken());
            arg.written = .{
                .type = if (f.ast.type_expr.unwrap()) |node| tree.getNodeSource(node) else "",
                .default = if (f.ast.value_expr.unwrap()) |node| tree.getNodeSource(node) else "",
            };
        };
        s.args = args;
    };
    result.stories = stories;
    return result;
}

/// Names the first page that shows or links to a story that does not exist. Null when all is well.
pub fn missingStory(arena: std.mem.Allocator, index: protocol.Index) error{OutOfMemory}!?[]const u8 {
    for (index.pages) |page| {
        var references: site.markdown.References = .{ .text = page.text };
        while (references.next()) |reference| {
            const id = reference[0 .. std.mem.indexOfScalar(u8, reference, '?') orelse reference.len];
            if (site.find(index.stories, id) != null) continue;
            const line = std.mem.count(u8, page.text[0 .. @intFromPtr(reference.ptr) - @intFromPtr(page.text.ptr)], "\n") + 1;
            return try std.fmt.allocPrint(arena, "{s}:{d}: error: there is no story with the id \"{s}\"", .{ page.path, line, id });
        }
    }
    return null;
}

const Files = struct {
    arena: std.mem.Allocator,
    sources: []const protocol.File,
    parsed: std.StringHashMapUnmanaged(File) = .empty,

    /// `name` is a file as Zig names it: "src.forms.button" for "src/forms/button.zig".
    fn named(files: *Files, name: []const u8) !?File {
        for (files.sources) |s| if (isNamed(s.path, name)) return try files.parse(s);
        return null;
    }

    fn parse(files: *Files, source: protocol.File) !File {
        const entry = try files.parsed.getOrPut(files.arena, source.path);
        if (!entry.found_existing) entry.value_ptr.* = .{
            .path = source.path,
            .tree = try .parse(files.arena, try files.arena.dupeZ(u8, source.text), .zig),
        };
        return entry.value_ptr.*;
    }

    const Field = struct { file: File, field: Ast.full.ContainerField };

    /// The field `path`, such as "author.name", of the struct that Zig names `type_name`.
    fn field(files: *Files, type_name: []const u8, path: []const u8) !?Field {
        for (files.sources) |s| {
            const without = moduleLength(s.path, type_name) orelse continue;
            const file = try files.parse(s);
            const members = container(file.tree, file.tree.rootDecls(), type_name[without..]) orelse return null;
            return fieldIn(file, members, path);
        }
        return null;
    }

    fn fieldIn(file: File, members: Members, path: []const u8) ?Field {
        const dot = std.mem.indexOfScalar(u8, path, '.');
        const name = path[0 .. dot orelse path.len];
        for (members.slice(file.tree)) |member| {
            const f = file.tree.fullContainerField(member) orelse continue;
            if (!sameName(file.tree.tokenSlice(f.ast.main_token), name)) continue;
            const rest = if (dot) |d| path[d + 1 ..] else return .{ .file = file, .field = f };
            const type_node = f.ast.type_expr.unwrap() orelse return null;
            if (Members.of(file.tree, type_node)) |inner| return fieldIn(file, inner, rest);
            if (file.tree.nodeTag(type_node) != .identifier) return null;
            const inner = container(file.tree, file.tree.rootDecls(), file.tree.getNodeSource(type_node)) orelse return null;
            return fieldIn(file, inner, rest);
        }
        return null;
    }
};

const File = struct {
    path: []const u8,
    tree: Ast,

    fn source(file: File, node: Node) protocol.Source {
        const first = file.tree.firstToken(node);
        const start = file.tree.tokenStart(first);
        const last = file.tree.lastToken(node);
        const end = file.tree.tokenStart(last) + file.tree.tokenSlice(last).len;
        const semicolon: usize = if (end < file.tree.source.len and file.tree.source[end] == ';') 1 else 0;
        return .{
            .path = file.path,
            .line = @intCast(std.mem.count(u8, file.tree.source[0..start], "\n") + 1),
            .code = file.tree.source[start .. end + semicolon],
        };
    }

    /// The doc comment before `token`.
    fn comment(file: File, arena: std.mem.Allocator, token: Ast.TokenIndex) ![]const u8 {
        var first = token;
        while (first > 0 and file.tree.tokenTag(first - 1) == .doc_comment) first -= 1;
        return file.join(arena, first, token);
    }

    /// The `//!` comment at the top.
    fn header(file: File, arena: std.mem.Allocator) ![]const u8 {
        var end: Ast.TokenIndex = 0;
        while (end < file.tree.tokens.len and file.tree.tokenTag(end) == .container_doc_comment) end += 1;
        return file.join(arena, 0, end);
    }

    fn join(file: File, arena: std.mem.Allocator, first: Ast.TokenIndex, end: Ast.TokenIndex) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (first..end) |t| {
            const line = file.tree.tokenSlice(@intCast(t))[3..];
            if (out.items.len > 0) try out.append(arena, '\n');
            try out.appendSlice(arena, std.mem.trimEnd(u8, if (std.mem.startsWith(u8, line, " ")) line[1..] else line, " \r"));
        }
        return out.items;
    }
};

const Members = struct {
    first: [2]Node,
    decl: Ast.full.ContainerDecl,
    in_buffer: bool,

    fn of(tree: Ast, node: Node) ?Members {
        var m: Members = undefined;
        m.decl = tree.fullContainerDecl(&m.first, node) orelse return null;
        // Small containers are kept in the buffer, which moves when this is returned.
        m.in_buffer = m.decl.ast.members.ptr == &m.first;
        return m;
    }

    fn slice(m: *const Members, _: Ast) []const Node {
        return if (m.in_buffer) m.first[0..m.decl.ast.members.len] else m.decl.ast.members;
    }
};

/// Follows "Outer.Inner" from `decls`.
fn container(tree: Ast, decls: []const Node, path: []const u8) ?Members {
    const dot = std.mem.indexOfScalar(u8, path, '.');
    const node = find(tree, decls, path[0 .. dot orelse path.len]) orelse return null;
    const decl = tree.fullVarDecl(node) orelse return null;
    const members = Members.of(tree, decl.ast.init_node.unwrap() orelse return null) orelse return null;
    return if (dot) |d| container(tree, members.slice(tree), path[d + 1 ..]) else members;
}

fn find(tree: Ast, decls: []const Node, name: []const u8) ?Node {
    for (decls) |node| {
        const decl = tree.fullVarDecl(node) orelse continue;
        if (sameName(tree.tokenSlice(decl.ast.mut_token + 1), name)) return node;
    }
    return null;
}

fn sameName(token: []const u8, name: []const u8) bool {
    if (std.mem.eql(u8, token, name)) return true;
    return token.len > 3 and std.mem.startsWith(u8, token, "@\"") and std.mem.eql(u8, token[2 .. token.len - 1], name);
}

fn isNamed(path: []const u8, name: []const u8) bool {
    const stem = std.mem.cutSuffix(u8, path, ".zig") orelse return false;
    if (stem.len != name.len) return false;
    for (stem, name) |p, n| if ((if (p == '/') '.' else p) != n) return false;
    return true;
}

/// Where the declaration starts in `type_name`, if the type comes from the file at `path`.
fn moduleLength(path: []const u8, type_name: []const u8) ?usize {
    const length = path.len -| ".zig".len;
    if (type_name.len <= length + 1 or type_name[length] != '.' or !isNamed(path, type_name[0..length])) return null;
    // "src.button.stories.X" is in button.stories.zig, not in button.zig.
    if (std.mem.startsWith(u8, type_name[length + 1 ..], "stories.")) return null;
    return length + 1;
}

const testing = std.testing;

test describe {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const story_file =
        \\//! Buttons do things.
        \\const button = @import("button.zig");
        \\
        \\pub const meta: zbook.Meta = .{ .title = "B" };
        \\/// When there is
        \\/// nothing to do.
        \\pub const off: Story = .{
        \\    .args = .{ .on = false },
        \\};
        \\pub const @"2nd": Story = .{ .args = .{} };
    ;
    const component =
        \\pub const Args = struct {
        \\    /// Whether it works.
        \\    on: bool = true,
        \\    who: struct {
        \\        /// In full.
        \\        name: []const u8 = "",
        \\    } = .{},
        \\    where: Address = .{},
        \\    plain: u8 = 0,
        \\};
        \\const Address = struct { x: u8 = 0,
        \\    /// Five digits.
        \\    zip: u32 = 0 };
    ;
    const args = [_]protocol.Arg{
        .{ .name = "on", .type = .boolean },        .{ .name = "who.name", .type = .text },
        .{ .name = "where.zip", .type = .integer }, .{ .name = "plain", .type = .integer },
    };
    const index = try describe(arena, .{
        .stories = &.{
            .{ .id = "b--off", .title = "B", .name = "Off", .args = &args, .origin = .{ .file = "src.button.stories", .declaration = "off", .args = "src.button.Args" } },
            .{ .id = "b--2nd", .title = "B", .name = "2nd", .args = &args, .origin = .{ .file = "src.button.stories", .declaration = "2nd", .args = "src.button.stories.gone" } },
            .{ .id = "a--x", .title = "A", .name = "X", .origin = .{ .file = "src.missing", .declaration = "x", .args = "src.missing.X" } },
        },
        .sources = &.{ .{ .path = "src/button.zig", .text = component }, .{ .path = "src/button.stories.zig", .text = story_file } },
    });
    try testing.expectEqualStrings("a--x", index.stories[0].id);
    try testing.expectEqual(null, index.stories[0].source);
    const off = index.stories[1];
    try testing.expectEqualStrings("pub const off: Story = .{\n    .args = .{ .on = false },\n};", off.source.?.code);
    try testing.expectEqual(7, off.source.?.line);
    try testing.expectEqualStrings("src/button.stories.zig", off.source.?.path);
    try testing.expectEqualStrings("When there is\nnothing to do.", off.description);
    try testing.expectEqualStrings("Buttons do things.", off.about);
    for ([_][]const u8{ "Whether it works.", "In full.", "Five digits.", "" }, off.args) |expected, arg|
        try testing.expectEqualStrings(expected, arg.description);
    try testing.expectEqualStrings("[]const u8", off.args[1].written.?.type);
    try testing.expectEqualStrings("true", off.args[0].written.?.default);
    try testing.expectEqualStrings("pub const @\"2nd\": Story = .{ .args = .{} };", index.stories[2].source.?.code);
}

test missingStory {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const stories = [_]protocol.StoryInfo{.{ .id = "a--b", .title = "A", .name = "B" }};
    try testing.expectEqual(null, try missingStory(state.allocator(), .{ .stories = &stories, .pages = &.{.{ .path = "x.md", .text = "{{story a--b?arg.x=1}}" }} }));
    try testing.expectEqualStrings("x.md:3: error: there is no story with the id \"a--c\"", (try missingStory(state.allocator(), .{
        .stories = &stories,
        .pages = &.{.{ .path = "x.md", .text = "[ok](story:a--b)\n\n{{story a--c}}" }},
    })).?);
}
