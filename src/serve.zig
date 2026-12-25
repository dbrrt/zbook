//! The renderer's side of the protocol: a program that answers questions about its stories.
const std = @import("std");
const protocol = @import("protocol.zig");
const story = @import("story.zig");
const Html = @import("html.zig").Html;

/// Everything a renderer is made of. The build helper writes one.
pub const Book = struct {
    /// Every imported story file.
    files: []const type,
    /// An imported file that applies to all stories.
    project: type = struct {},
    /// The text of the files that descriptions and source code are read from.
    sources: []const protocol.File = &.{},
    /// Markdown files.
    pages: []const protocol.File = &.{},
};

/// Answers the host until it closes standard input.
pub fn serve(init: std.process.Init, comptime book: Book) !void {
    var in_buffer: [4096]u8 = undefined;
    var in = std.Io.File.stdin().readerStreaming(init.io, &in_buffer);
    var out_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    try answer(init.gpa, &in.interface, &out.interface, comptime stories(book));
}

pub fn stories(comptime book: Book) Stories {
    const Project = book.project;
    return .{
        .entries = story.index(Project, book.files),
        .globals = story.globals(Project),
        .head = if (@hasDecl(Project, "head")) Project.head else null,
        .assets = if (@hasDecl(Project, "assets")) Project.assets else null,
        .brand = if (@hasDecl(Project, "brand")) Project.brand else .{},
        .sources = book.sources,
        .pages = book.pages,
    };
}

pub const Stories = struct {
    entries: []const story.Entry,
    globals: []const story.Global = &.{},
    head: ?*const fn (*Html) anyerror!void = null,
    assets: ?[]const u8 = null,
    brand: protocol.Brand = .{},
    sources: []const protocol.File = &.{},
    pages: []const protocol.File = &.{},
};

pub fn answer(gpa: std.mem.Allocator, in: *std.Io.Reader, out: *std.Io.Writer, book: Stories) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var greeted = false;
    while (try protocol.read(protocol.Request, arena, in)) |request| : (_ = state.reset(.retain_capacity)) {
        const response = try respond(arena, book, request, &greeted);
        const frame = protocol.encode(arena, response) catch |e| switch (e) {
            error.FrameTooLarge => try protocol.encode(arena, failure(.render_failed, "the story's HTML is larger than 16 MiB")),
            else => return e,
        };
        try out.writeAll(frame);
        try out.flush();
    }
}

pub fn respond(arena: std.mem.Allocator, book: Stories, request: protocol.Request, greeted: *bool) !protocol.Response {
    switch (request) {
        .hello => |hello| {
            if (hello.version != protocol.version) return failure(.version_mismatch, try std.fmt.allocPrint(
                arena,
                "zbook speaks protocol {d} but these stories were built with a zbook that speaks protocol {d}; use the same zbook version for both",
                .{ hello.version, protocol.version },
            ));
            greeted.* = true;
            return .{ .hello = .{ .version = protocol.version } };
        },
        else => if (!greeted.*) return failure(.bad_request, "the first request must be hello"),
    }
    switch (request) {
        .hello => unreachable,
        .list => {
            const infos = try arena.alloc(protocol.StoryInfo, book.entries.len);
            for (infos, book.entries) |*info, entry| info.* = .{
                .id = entry.id,
                .title = entry.title,
                .name = entry.name,
                .args = try entry.args(arena),
                .canvas = entry.canvas,
                .tags = entry.tags,
                .actions = entry.actions,
                .steps = entry.steps,
                .screenshot = entry.screenshot,
                .ignored_rules = entry.ignored_rules,
                .origin = entry.origin,
            };
            var head: std.Io.Writer.Allocating = .init(arena);
            var h: Html = .init(&head.writer);
            if (book.head) |write| write(&h) catch |e| return failure(.render_failed, try std.fmt.allocPrint(arena, "the project's head returned error.{t}", .{e}));
            h.finish() catch return failure(.render_failed, try std.fmt.allocPrint(arena, "the project's head never closed <{s}>", .{h.stack[h.depth - 1]}));
            return .{ .index = .{
                .stories = infos,
                .globals = book.globals,
                .head = head.written(),
                .assets = book.assets,
                .brand = book.brand,
                .sources = book.sources,
                .pages = book.pages,
            } };
        },
        .render => |render| {
            const entry = for (book.entries) |entry| {
                if (std.mem.eql(u8, entry.id, render.id)) break entry;
            } else return failure(.unknown_story, "there is no story with this id");
            var html: std.Io.Writer.Allocating = .init(arena);
            var h: Html = .init(&html.writer);
            var refused: std.ArrayList(protocol.Refusal) = .empty;
            entry.render(&h, .{
                .arena = arena,
                .args = render.args,
                .globals = try choose(arena, book.globals, render.globals, &refused),
                .refused = &refused,
            }) catch |e| return failure(.render_failed, try std.fmt.allocPrint(arena, "the story returned error.{t}", .{e}));
            h.finish() catch return failure(.render_failed, try std.fmt.allocPrint(arena, "<{s}> was never closed", .{h.stack[h.depth - 1]}));
            return .{ .rendered = .{ .html = html.written(), .refused = refused.items } };
        },
    }
}

/// Gives every global a value: the one asked for if it is an option, and otherwise the first.
fn choose(arena: std.mem.Allocator, globals: []const story.Global, asked: []const protocol.Setting, refused: *std.ArrayList(protocol.Refusal)) ![]const protocol.Setting {
    const chosen = try arena.alloc(protocol.Setting, globals.len);
    for (chosen, globals) |*c, g| c.* = .{ .name = g.name, .value = g.options[0] };
    for (asked) |a| {
        const reason = for (globals, chosen) |g, *c| {
            if (!std.mem.eql(u8, g.name, a.name)) continue;
            const wanted = a.value orelse "";
            for (g.options) |option| {
                if (!std.mem.eql(u8, option, wanted)) continue;
                c.value = option;
                break;
            } else break try std.fmt.allocPrint(arena, "expected one of: {s}", .{try std.mem.join(arena, ", ", g.options)});
            break null;
        } else "there is no global with this name";
        if (reason) |r| try refused.append(arena, .{ .name = a.name, .reason = r });
    }
    return chosen;
}

fn failure(code: protocol.Failure.Code, message: []const u8) protocol.Response {
    return .{ .failure = .{ .code = code, .message = message } };
}

const testing = std.testing;

const sample = struct {
    pub const meta: story.Meta = .{ .title = "Sample" };
    const Args = struct { word: []const u8 = "hi" };
    pub const good: story.Story(Args) = .{ .args = .{} };
    pub const bad: story.Story(Args) = .{ .args = .{}, .render = fails };
    pub const open: story.Story(Args) = .{ .args = .{}, .render = leavesOpen };
    pub fn render(h: *Html, args: Args) !void {
        try h.element("p", .{}, args.word);
    }
    fn fails(_: *Html, _: Args) !void {
        return error.Broken;
    }
    fn leavesOpen(h: *Html, _: Args) !void {
        try h.open("div", .{});
    }
};

fn converse(arena: std.mem.Allocator, requests: []const protocol.Request) ![]const protocol.Response {
    var input: std.ArrayList(u8) = .empty;
    for (requests) |r| try input.appendSlice(arena, try protocol.encode(arena, r));
    var in: std.Io.Reader = .fixed(input.items);
    var out: std.Io.Writer.Allocating = .init(arena);
    try answer(testing.allocator, &in, &out.writer, .{ .entries = story.index(struct {}, .{sample}) });
    var replies: std.Io.Reader = .fixed(out.written());
    var list: std.ArrayList(protocol.Response) = .empty;
    while (try protocol.read(protocol.Response, arena, &replies)) |r| try list.append(arena, r);
    return list.items;
}

test "lists and renders stories; a failing story does not stop the next one" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const replies = try converse(state.allocator(), &.{
        .{ .hello = .{ .version = protocol.version } },
        .{ .list = .{} },
        .{ .render = .{ .id = "sample--bad" } },
        .{ .render = .{ .id = "sample--open" } },
        .{ .render = .{ .id = "nope" } },
        .{ .render = .{ .id = "sample--good" } },
        .{ .render = .{ .id = "sample--good", .args = &.{ .{ .name = "word", .value = "<" }, .{ .name = "no", .value = "x" } } } },
    });
    try testing.expectEqual(7, replies.len);
    try testing.expectEqual(3, replies[1].index.stories.len);
    try testing.expectEqualStrings("the story returned error.Broken", replies[2].failure.message);
    try testing.expectEqualStrings("<div> was never closed", replies[3].failure.message);
    try testing.expectEqual(.unknown_story, replies[4].failure.code);
    try testing.expectEqualStrings("hi", replies[1].index.stories[0].args[0].value.?);
    try testing.expectEqualStrings("<p>hi</p>", replies[5].rendered.html);
    try testing.expectEqualStrings("<p>&lt;</p>", replies[6].rendered.html);
    try testing.expectEqualStrings("no", replies[6].rendered.refused[0].name);
}

test "a version mismatch is explained and blocks other requests" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const replies = try converse(state.allocator(), &.{ .{ .hello = .{ .version = 99 } }, .{ .list = .{} } });
    try testing.expectEqual(.version_mismatch, replies[0].failure.code);
    try testing.expect(std.mem.indexOf(u8, replies[0].failure.message, "protocol 99") != null);
    try testing.expectEqual(.bad_request, replies[1].failure.code);
}

test "globals fall back to their first option" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const globals = [_]story.Global{ .{ .name = "theme", .options = &.{ "light", "dark" } }, .{ .name = "locale", .options = &.{ "en", "fr" } } };
    var refused: std.ArrayList(protocol.Refusal) = .empty;
    const chosen = try choose(arena, &globals, &.{
        .{ .name = "locale", .value = "fr" },
        .{ .name = "theme", .value = "blue" },
        .{ .name = "nope", .value = "x" },
    }, &refused);
    try testing.expectEqualStrings("light", chosen[0].value.?);
    try testing.expectEqualStrings("fr", chosen[1].value.?);
    try testing.expectEqualStrings("expected one of: light, dark", refused.items[0].reason);
    try testing.expectEqualStrings("there is no global with this name", refused.items[1].reason);
}
