//! The page around the preview: a sidebar with every story, and a frame showing the selected one.
const std = @import("std");
const zbook = @import("zbook");
const StoryInfo = zbook.protocol.StoryInfo;
const Html = zbook.Html;

pub const Page = struct {
    /// In the order of `lessThan`.
    stories: []const StoryInfo,
    revision: []const u8,
    content: Content = .missing,

    pub const Content = union(enum) {
        story: StoryInfo,
        /// The link names no story.
        missing,
        /// The project has no stories.
        empty,
        /// Nothing has been built yet; this is why.
        problem: []const u8,
    };
};

pub fn write(out: *std.Io.Writer, page: Page) Html.Error!void {
    const selected = if (page.content == .story) page.content.story else null;
    var h: Html = .init(out);
    try out.writeAll("<!doctype html>");
    try h.open("html", .{ .lang = "en" });
    try h.open("head", .{});
    try h.open("meta", .{ .charset = "utf-8" });
    try h.open("meta", .{ .name = "viewport", .content = "width=device-width, initial-scale=1" });
    try h.open("title", .{});
    if (selected) |s| try h.print("{s} / {s} - ", .{ s.title, s.name });
    try h.text("zbook");
    try h.close("title");
    try h.open("link", .{ .rel = "stylesheet", .href = "/_zbook/manager.css" });
    try liveScript(&h, page.revision);
    try h.open("script", .{ .src = "/_zbook/manager.js", .@"defer" = true });
    try h.close("script");
    try h.close("head");
    try h.open("body", .{});

    try h.open("nav", .{ .@"aria-label" = "Stories" });
    try h.element("strong", .{ .class = "brand" }, "zbook");
    try sidebar(&h, page.stories, selected);
    try h.close("nav");

    try h.open("main", .{});
    switch (page.content) {
        .story => |s| {
            var buffer: [max_link]u8 = undefined;
            const preview = try link(&buffer, "/preview/", s.id);
            try h.open("header", .{});
            try h.open("h1", .{});
            try h.print("{s} / {s}", .{ s.title, s.name });
            try h.close("h1");
            try h.open("a", .{ .href = preview, .target = "_blank" });
            try h.text("Open preview");
            try h.close("a");
            try h.close("header");
            try h.open("iframe", .{ .title = "Preview", .src = preview });
            try h.close("iframe");
        },
        .missing => try h.element("p", .{ .class = "empty" }, "There is no story with this link. It may have been renamed."),
        .empty => try h.element("p", .{ .class = "empty" }, "No stories yet. Add a file that ends in .stories.zig."),
        .problem => |problem| {
            try h.open("div", .{ .class = "problem", .role = "alert" });
            try h.element("h1", .{}, "The stories did not build");
            try h.element("pre", .{ .tabindex = 0 }, problem);
            try h.close("div");
        },
    }
    try h.close("main");
    try h.close("body");
    try h.close("html");
    try h.finish();
}

/// Reloads the page when `revision` is no longer the newest.
pub fn liveScript(h: *Html, revision: []const u8) Html.Error!void {
    try h.open("script", .{ .src = "/_zbook/live.js", .@"data-revision" = revision, .@"defer" = true });
    try h.close("script");
}

/// `stories` must be in the order of `lessThan`.
fn sidebar(h: *Html, stories: []const StoryInfo, selected: ?StoryInfo) Html.Error!void {
    var title: []const u8 = "";
    var depth: usize = 0;
    try h.open("ul", .{});
    for (stories) |s| {
        if (depth == 0 or !std.mem.eql(u8, s.title, title)) {
            const shared = if (depth == 0) 0 else sharedParts(title, s.title);
            while (depth > shared) : (depth -= 1) try closeGroup(h);
            var parts = std.mem.splitScalar(u8, s.title, '/');
            for (0..shared) |_| _ = parts.next();
            while (parts.next()) |part| : (depth += 1) {
                try h.open("li", .{});
                try h.open("details", .{ .open = true });
                try h.element("summary", .{}, std.mem.trim(u8, part, " "));
                try h.open("ul", .{});
            }
            title = s.title;
        }
        const current = if (selected) |sel| std.mem.eql(u8, sel.id, s.id) else false;
        var buffer: [max_link]u8 = undefined;
        try h.open("li", .{});
        try h.open("a", .{ .href = try link(&buffer, "/story/", s.id), .@"aria-current" = if (current) @as(?[]const u8, "page") else null });
        try h.text(s.name);
        try h.close("a");
        try h.close("li");
    }
    while (depth > 0) : (depth -= 1) try closeGroup(h);
    try h.close("ul");
}

const max_link = 1024;

fn link(buffer: []u8, prefix: []const u8, id: []const u8) Html.Error![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}{s}", .{ prefix, id }) catch error.WriteFailed;
}

fn closeGroup(h: *Html) Html.Error!void {
    try h.close("ul");
    try h.close("details");
    try h.close("li");
}

fn sharedParts(a: []const u8, b: []const u8) usize {
    var left = std.mem.splitScalar(u8, a, '/');
    var right = std.mem.splitScalar(u8, b, '/');
    var n: usize = 0;
    while (left.next()) |x| : (n += 1) if (!std.mem.eql(u8, x, right.next() orelse break)) break;
    return n;
}

/// Orders titles part by part, so a group's members stay together.
pub fn lessThan(_: void, a: StoryInfo, b: StoryInfo) bool {
    var left = std.mem.splitScalar(u8, a.title, '/');
    var right = std.mem.splitScalar(u8, b.title, '/');
    while (left.next()) |x| {
        const y = right.next() orelse return false;
        switch (std.ascii.orderIgnoreCase(x, y)) {
            .lt => return true,
            .gt => return false,
            .eq => switch (std.mem.order(u8, x, y)) {
                .lt => return true,
                .gt => return false,
                .eq => {},
            },
        }
    }
    return right.next() != null;
}

const testing = std.testing;

fn render(arena: std.mem.Allocator, stories: []const StoryInfo, selected: ?StoryInfo) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    try write(&out.writer, .{ .stories = stories, .revision = "1", .content = if (selected) |s| .{ .story = s } else .empty });
    return out.written();
}

test "groups nest, and only the selected story is current" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var stories = [_]StoryInfo{
        .{ .id = "forms-button--b", .title = "Forms/Button", .name = "B" },
        .{ .id = "card--a", .title = "Card", .name = "A" },
        .{ .id = "forms--x", .title = "Forms", .name = "X" },
        .{ .id = "forms-button-extra--e", .title = "Forms/Button Extra", .name = "E" },
        .{ .id = "forms-button--c", .title = "Forms/Button", .name = "<C>" },
    };
    std.mem.sort(StoryInfo, &stories, {}, lessThan);
    const html = try render(state.allocator(), &stories, stories[2]);
    const start = std.mem.indexOf(u8, html, "<ul>").?;
    try testing.expectEqualStrings("<ul>" ++
        "<li><details open><summary>Card</summary><ul><li><a href=\"/story/card--a\">A</a></li></ul></details></li>" ++
        "<li><details open><summary>Forms</summary><ul><li><a href=\"/story/forms--x\">X</a></li>" ++
        "<li><details open><summary>Button</summary><ul><li><a href=\"/story/forms-button--b\" aria-current=\"page\">B</a></li>" ++
        "<li><a href=\"/story/forms-button--c\">&lt;C&gt;</a></li></ul></details></li>" ++
        "<li><details open><summary>Button Extra</summary><ul><li><a href=\"/story/forms-button-extra--e\">E</a></li></ul></details></li>" ++
        "</ul></details></li></ul>", html[start..std.mem.indexOf(u8, html, "</nav>").?]);
    try testing.expect(std.mem.indexOf(u8, html, "<iframe title=\"Preview\" src=\"/preview/forms-button--b\">") != null);
}

test "an empty workshop says what to do" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try testing.expect(std.mem.indexOf(u8, try render(state.allocator(), &.{}, null), ".stories.zig") != null);
}
