//! The renderer's side of the protocol: a program that answers questions about its stories.
const std = @import("std");
const protocol = @import("protocol.zig");
const story = @import("story.zig");
const Html = @import("html.zig").Html;

/// Answers the host until it closes standard input. `files` is a tuple of imported story files.
pub fn serve(init: std.process.Init, comptime files: anytype) !void {
    var in_buffer: [4096]u8 = undefined;
    var in = std.Io.File.stdin().readerStreaming(init.io, &in_buffer);
    var out_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    try answer(init.gpa, &in.interface, &out.interface, comptime story.index(files));
}

pub fn answer(gpa: std.mem.Allocator, in: *std.Io.Reader, out: *std.Io.Writer, entries: []const story.Entry) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var greeted = false;
    while (try protocol.read(protocol.Request, arena, in)) |request| : (_ = state.reset(.retain_capacity)) {
        const response = try respond(arena, entries, request, &greeted);
        const frame = protocol.encode(arena, response) catch |e| switch (e) {
            error.FrameTooLarge => try protocol.encode(arena, failure(.render_failed, "the story's HTML is larger than 16 MiB")),
            else => return e,
        };
        try out.writeAll(frame);
        try out.flush();
    }
}

fn respond(arena: std.mem.Allocator, entries: []const story.Entry, request: protocol.Request, greeted: *bool) !protocol.Response {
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
            const infos = try arena.alloc(protocol.StoryInfo, entries.len);
            for (infos, entries) |*info, entry| info.* = .{
                .id = entry.id,
                .title = entry.title,
                .name = entry.name,
                .args = try entry.args(arena),
            };
            return .{ .index = .{ .stories = infos } };
        },
        .render => |render| {
            const entry = for (entries) |entry| {
                if (std.mem.eql(u8, entry.id, render.id)) break entry;
            } else return failure(.unknown_story, "there is no story with this id");
            var html: std.Io.Writer.Allocating = .init(arena);
            var h: Html = .init(&html.writer);
            var refused: std.ArrayList(protocol.Refusal) = .empty;
            entry.render(&h, .{ .arena = arena, .settings = render.args, .refused = &refused }) catch |e| return failure(.render_failed, try std.fmt.allocPrint(arena, "the story returned error.{t}", .{e}));
            h.finish() catch return failure(.render_failed, try std.fmt.allocPrint(arena, "<{s}> was never closed", .{h.stack[h.depth - 1]}));
            return .{ .rendered = .{ .html = html.written(), .refused = refused.items } };
        },
    }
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
    try answer(testing.allocator, &in, &out.writer, story.index(.{sample}));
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
