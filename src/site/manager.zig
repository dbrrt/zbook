//! The page around the preview: a sidebar with every story, and a frame showing the selected one.
const std = @import("std");
const zbook = @import("zbook");
const Html = zbook.Html;
const canvas = @import("canvas.zig");
const search = @import("search.zig");
const View = @import("view.zig").View;
const protocol = zbook.protocol;
const StoryInfo = protocol.StoryInfo;
const Links = @import("site.zig").Links;

pub const Error = Html.Error || error{OutOfMemory};

pub const Page = struct {
    arena: std.mem.Allocator,
    links: Links = .{},
    /// Its stories are in the order of `lessThan`.
    book: protocol.Index,
    revision: []const u8,
    /// Only what differs from the story and the defaults.
    view: View = .{},
    content: Content = .missing,
    /// The id of the story to mark in the sidebar.
    at: ?[]const u8 = null,
    /// What to search for. The sidebar lists what matches.
    query: []const u8 = "",

    pub const Content = union(enum) {
        story: StoryInfo,
        /// Only the sidebar has something to show.
        search,
        /// The link names no story.
        missing,
        /// The project has no stories.
        empty,
        /// Nothing has been built yet; this is why.
        problem: []const u8,
    };

    /// The address of a page of this kind. Every address with an id is made here.
    pub fn link(page: Page, comptime kind: []const u8, id: []const u8, view: View) error{OutOfMemory}![]const u8 {
        return std.fmt.allocPrint(page.arena, "{s}" ++ kind ++ "/{s}{s}{f}", .{ page.links.root, id, page.links.tail, view });
    }

    /// The story as it is, with the choices that move along.
    fn story(page: Page, s: StoryInfo) error{OutOfMemory}![]const u8 {
        return page.link("story", s.id, try page.view.shared(page.arena, page.book.globals));
    }
};

/// Writes the start of a page up to where its head can go on.
pub fn begin(h: *Html, links: Links, title: []const u8, style: ?[]const u8) Html.Error!void {
    try h.out.writeAll("<!doctype html>");
    try h.open("html", .{ .lang = "en" });
    try h.open("head", .{});
    try h.open("meta", .{ .charset = "utf-8" });
    try h.open("meta", .{ .name = "viewport", .content = "width=device-width, initial-scale=1" });
    try h.element("title", .{}, title);
    if (style) |name| {
        try h.out.writeAll("<script src=\"");
        try zbook.escape(h.out, links.root);
        try h.out.writeAll("_zbook/theme.js\"></script>");
        try stylesheet(h, links, name);
    }
}

pub fn stylesheet(h: *Html, links: Links, name: []const u8) Html.Error!void {
    try h.out.writeAll("<link rel=\"stylesheet\" href=\"");
    try zbook.escape(h.out, links.root);
    try h.out.print("_zbook/{s}\">", .{name});
}

pub fn script(h: *Html, links: Links, name: []const u8) Html.Error!void {
    try h.out.writeAll("<script defer src=\"");
    try zbook.escape(h.out, links.root);
    try h.out.print("_zbook/{s}\"></script>", .{name});
}

/// Reloads the page when `revision` is no longer the newest.
pub fn liveScript(h: *Html, links: Links, revision: []const u8) Html.Error!void {
    try h.out.writeAll("<script defer data-revision=\"");
    try zbook.escape(h.out, revision);
    try h.out.writeAll("\" src=\"");
    try zbook.escape(h.out, links.root);
    try h.out.writeAll("_zbook/live.js\"></script>");
}

pub fn write(out: *std.Io.Writer, page: Page) Error!void {
    const selected = if (page.content == .story) page.content.story else null;
    var h: Html = .init(out);
    const title = if (selected) |x| try std.fmt.allocPrint(page.arena, "{s} / {s} - {s}", .{ x.title, x.name, page.book.brand.name }) else page.book.brand.name;
    try begin(&h, page.links, title, "manager.css");
    try liveScript(&h, page.links, page.revision);
    try script(&h, page.links, "manager.js");
    try h.close("head");
    try h.open("body", .{});

    // Only small screens hide the sidebar, and only they show this.
    try h.element("button", .{ .class = "menu", .popovertarget = "sidebar" }, "Stories");
    try h.open("nav", .{ .id = "sidebar", .popover = "auto", .@"aria-label" = "Stories" });
    try h.open("strong", .{ .class = "brand" });
    if (page.book.brand.logo) |logo| try h.open("img", .{ .src = try std.fmt.allocPrint(page.arena, "{s}assets/{s}", .{ page.links.root, logo }), .alt = "" });
    try h.text(page.book.brand.name);
    try h.close("strong");
    try h.open("search", .{});
    try h.open("form", .{ .id = "search", .action = try std.fmt.allocPrint(page.arena, "{s}search{s}", .{ page.links.root, page.links.tail }) });
    try h.open("input", .{ .type = "search", .name = "q", .value = page.query, .placeholder = "Search", .@"aria-label" = "Search stories", .autocomplete = "off" });
    try h.close("form");
    try h.close("search");
    const found = try search.find(page.arena, page.book.stories, page.query);
    try h.open("div", .{ .id = "stories" });
    try sidebar(&h, page, found);
    try h.close("div");
    try h.open("details", .{ .class = "keys" });
    try h.element("summary", .{}, "Keyboard");
    try h.open("dl", .{});
    for ([_][2][]const u8{
        .{ "/", "Search" },          .{ "Enter", "Open the first match" },
        .{ "j", "Next story" },      .{ "k", "Previous story" },
        .{ "r", "Reset arguments" }, .{ "p", "Go to the preview" },
        .{ "?", "Show these keys" },
    }) |key| {
        try h.open("dt", .{});
        try h.element("kbd", .{}, key[0]);
        try h.close("dt");
        try h.element("dd", .{}, key[1]);
    }
    try h.close("dl");
    try h.close("details");
    try h.open("div", .{ .class = "settings" });
    try h.open("label", .{});
    try h.text("Look ");
    try h.open("select", .{ .id = "theme" });
    for ([_][2][]const u8{ .{ "", "As the system" }, .{ "light", "Light" }, .{ "dark", "Dark" } }) |x| try h.element("option", .{ .value = x[0] }, x[1]);
    try h.close("select");
    try h.close("label");
    try h.open("label", .{});
    try h.text("Panels ");
    try h.open("select", .{ .id = "layout" });
    for ([_][2][]const u8{ .{ "", "Below" }, .{ "right", "On the right" } }) |x| try h.element("option", .{ .value = x[0] }, x[1]);
    try h.close("select");
    try h.close("label");
    try h.close("div");
    try h.close("nav");

    try h.open("main", .{});
    switch (page.content) {
        .story => |s| {
            const preview = try page.link("preview", s.id, page.view);
            try h.open("header", .{});
            try h.open("h1", .{});
            try h.print("{s} / {s}", .{ s.title, s.name });
            try h.close("h1");
            for (page.book.globals) |g| try choice(&h, page, "global", g, page.view.global(g.name) orelse g.options[0]);
            for (canvas.tools) |t| try choice(&h, page, "view", t, page.view.tool(t.name) orelse canvas.default(t, s.canvas));
            try h.element("button", .{ .form = "view" }, "Apply");
            try h.open("a", .{ .href = preview, .target = "_blank" });
            try h.text("Open preview");
            try h.close("a");
            try h.close("header");
            const size = canvas.size(page.view.tool("size") orelse canvas.default(canvas.tools[0], s.canvas));
            try h.open("div", .{ .class = "canvas" });
            try h.open("iframe", .{
                .id = "preview",
                .title = "Preview",
                .src = preview,
                .width = if (size) |x| x.width else null,
                .height = if (size) |x| x.height else null,
            });
            try h.close("iframe");
            try h.close("div");
            try panels(&h, page, s);
        },
        .search => {
            try h.open("p", .{ .class = "empty" });
            try h.print("{d} {s}", .{ found.len, if (found.len == 1) "story matches" else "stories match" });
            try h.close("p");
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

/// A choice in the toolbar. It is part of the form that `controls` writes.
fn choice(h: *Html, page: Page, comptime kind: []const u8, g: protocol.Global, chosen: []const u8) Error!void {
    const name = try std.fmt.allocPrint(page.arena, kind ++ ".{s}", .{g.name});
    try h.open("label", .{ .class = "choice" });
    try h.text(g.name);
    try h.open("select", .{ .id = name, .name = name, .form = "view" });
    const listed = for (g.options) |option| {
        if (std.mem.eql(u8, option, chosen)) break true;
    } else false;
    // A size that only this story or this address uses.
    if (!listed) try h.element("option", .{ .selected = true }, chosen);
    for (g.options) |option| try h.element("option", .{ .selected = std.mem.eql(u8, option, chosen) }, option);
    try h.close("select");
    try h.close("label");
}

const tabs = [_][2][]const u8{ .{ "arguments", "Arguments" }, .{ "actions", "Actions" }, .{ "source", "Source" }, .{ "html", "HTML" } };

/// Works without a script: the chosen radio button decides which panel the stylesheet shows.
fn panels(h: *Html, page: Page, s: StoryInfo) Error!void {
    try h.open("div", .{ .class = "resize", .role = "separator", .tabindex = 0, .@"aria-label" = "Size of the panels", .@"aria-orientation" = "horizontal", .@"aria-valuemin" = 80, .@"aria-valuemax" = 2000, .@"aria-valuenow" = 280 });
    try h.close("div");
    try h.open("section", .{ .class = "panels", .@"aria-label" = "Panels" });
    try h.open("fieldset", .{ .class = "tabs" });
    try h.element("legend", .{}, "Show");
    for (tabs, 0..) |tab, i| {
        const id = try std.fmt.allocPrint(page.arena, "tab-{s}", .{tab[0]});
        try h.open("input", .{ .type = "radio", .name = "panel", .id = id, .value = tab[0], .checked = i == 0 });
        try h.element("label", .{ .@"for" = id }, tab[1]);
    }
    try h.close("fieldset");

    try h.open("div", .{ .class = "panel", .@"data-panel" = "arguments" });
    try controls(h, page, s);
    try h.close("div");

    try h.open("div", .{ .class = "panel", .@"data-panel" = "actions" });
    try h.open("noscript", .{});
    try h.element("p", .{ .class = "note" }, "Logging what happens in the preview needs JavaScript.");
    try h.close("noscript");
    try h.open("p", .{ .class = "note" });
    if (s.actions.len == 0) try h.text("This story logs no events.") else {
        try h.text("Logs ");
        for (s.actions, 0..) |action, i| try h.print("{s}{s}", .{ if (i == 0) "" else ", ", action });
        try h.text(" ");
        try h.element("button", .{ .type = "button", .id = "clear-log" }, "Clear");
    }
    try h.close("p");
    try h.open("ol", .{ .id = "log", .role = "log", .tabindex = 0, .@"aria-label" = "Actions" });
    try h.close("ol");
    try h.close("div");

    try h.open("div", .{ .class = "panel", .@"data-panel" = "source" });
    if (s.source) |source| {
        try h.open("p", .{ .class = "note" });
        try h.print("{s}:{d}", .{ source.path, source.line });
        try h.close("p");
        try h.element("pre", .{ .tabindex = 0 }, source.code);
    } else try h.element("p", .{ .class = "note" }, "The program that renders this story does not say where it is written.");
    try h.close("div");

    try h.open("div", .{ .class = "panel", .@"data-panel" = "html" });
    // Loaded once it is visible, so that nothing renders twice for a panel nobody looks at.
    try h.open("iframe", .{ .id = "html", .title = "HTML", .loading = "lazy", .src = try page.link("html", s.id, page.view) });
    try h.close("iframe");
    try h.close("div");
    try h.close("section");
}

/// A form that works by itself: sending it opens the story's address with the new arguments.
fn controls(h: *Html, page: Page, s: StoryInfo) Error!void {
    const action = try page.link("story", s.id, .{});
    try h.open("form", .{ .id = "view", .class = "controls", .action = action, .@"aria-label" = "Arguments" });
    try h.open("header", .{});
    try h.element("h2", .{}, "Arguments");
    if (page.view.args.len > 0) try h.element("a", .{ .href = try page.story(s) }, "Reset");
    try h.element("button", .{}, "Apply");
    try h.close("header");
    for (s.args, 0..) |arg, i| {
        const setting = page.view.arg(arg.name);
        const value = if (setting) |x| x.value else arg.value;
        const id = try std.fmt.allocPrint(page.arena, "arg-{d}", .{i});
        const name = try std.fmt.allocPrint(page.arena, "arg.{s}", .{arg.name});
        try h.open("div", .{ .class = "control" });
        if (arg.type == .unsupported) {
            try h.element("span", .{ .title = described(arg) }, arg.name);
            try h.open("span", .{ .class = "note" });
            try h.print("Set in the story only. There is no control for {s}.", .{arg.note});
            try h.close("span");
            try h.close("div");
            continue;
        }
        try h.element("label", .{ .@"for" = id, .title = described(arg) }, arg.name);
        try h.open("span", .{ .class = "value" });
        try control(h, arg, id, name, value);
        if (arg.optional) {
            try h.open("label", .{ .class = "none" });
            try h.open("input", .{ .type = "checkbox", .name = try std.fmt.allocPrint(page.arena, "null.{s}", .{arg.name}), .value = 1, .checked = value == null });
            try h.text("No value");
            try h.close("label");
        }
        try h.close("span");
        try h.close("div");
    }
    if (s.args.len == 0) try h.element("p", .{ .class = "note" }, "This story takes no arguments.");
    try h.close("form");
}

fn described(arg: protocol.Arg) ?[]const u8 {
    return if (arg.description.len > 0) arg.description else null;
}

fn control(h: *Html, arg: protocol.Arg, id: []const u8, name: []const u8, value: ?[]const u8) Html.Error!void {
    const text = value orelse "";
    switch (arg.type) {
        .unsupported => unreachable,
        .boolean => {
            // An unchecked box sends nothing, so the field before it says false. The last one counts.
            try h.open("input", .{ .type = "hidden", .name = name, .value = "false" });
            try h.open("input", .{ .type = "checkbox", .id = id, .name = name, .value = "true", .checked = std.mem.eql(u8, text, "true") });
        },
        .integer, .number => try h.open("input", .{
            .type = "number",
            .step = if (arg.type == .number) "any" else "1",
            .id = id,
            .name = name,
            .value = text,
        }),
        .text => {
            try h.open("textarea", .{ .id = id, .name = name, .rows = 1 });
            // Browsers drop the first newline.
            try h.text("\n");
            try h.text(text);
            try h.close("textarea");
        },
        .choice => {
            const known = for (arg.options) |option| {
                if (std.mem.eql(u8, option, text)) break true;
            } else false;
            const chosen = if (known) text else arg.value orelse "";
            try h.open("select", .{ .id = id, .name = name });
            for (arg.options) |option| try h.element("option", .{ .selected = std.mem.eql(u8, option, chosen) }, option);
            try h.close("select");
        },
    }
}

/// All stories as a tree, or the ones that match the search as a list.
fn sidebar(h: *Html, page: Page, found: []const StoryInfo) Error!void {
    // Sent along with a search, so that its links keep them.
    const kept = try page.view.shared(page.arena, page.book.globals);
    if (page.at) |id| try h.open("input", .{ .type = "hidden", .form = "search", .name = "at", .value = id });
    for (kept.globals) |g| try hidden(h, page, "global.{s}", g);
    for (kept.tools) |t| try hidden(h, page, "view.{s}", t);

    var tags: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (page.book.stories) |s| for (s.tags) |tag| try tags.put(page.arena, tag, {});
    if (tags.count() > 0) {
        try h.open("p", .{ .class = "tags" });
        for (tags.keys()) |tag| {
            const link = try std.fmt.allocPrint(page.arena, "{s}search{s}?q=tag:{s}", .{ page.links.root, page.links.tail, try encoded(page.arena, tag) });
            try h.element("a", .{ .href = link, .@"data-tag" = tag }, tag);
        }
        try h.close("p");
    }
    if (std.mem.trim(u8, page.query, " ").len == 0) return tree(h, page);
    if (found.len == 0) return h.element("p", .{ .class = "none-found" }, "No story matches.");
    try h.open("ul", .{ .class = "found" });
    for (found) |s| {
        try h.open("li", .{});
        try h.open("a", .{ .href = try page.story(s), .@"aria-current" = isAt(page, s) });
        try h.element("small", .{}, s.title);
        try h.text(" ");
        try h.text(s.name);
        try h.close("a");
        try h.close("li");
    }
    try h.close("ul");
}

fn hidden(h: *Html, page: Page, comptime name: []const u8, setting: protocol.Setting) Error!void {
    try h.open("input", .{ .type = "hidden", .form = "search", .name = try std.fmt.allocPrint(page.arena, name, .{setting.name}), .value = setting.value });
}

fn encoded(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    @import("view.zig").encode(&out.writer, text) catch return error.OutOfMemory;
    return out.written();
}

fn isAt(page: Page, s: StoryInfo) ?[]const u8 {
    const id = page.at orelse return null;
    return if (std.mem.eql(u8, id, s.id)) "page" else null;
}

/// Relies on the order of `lessThan`.
fn tree(h: *Html, page: Page) Error!void {
    var title: []const u8 = "";
    var depth: usize = 0;
    try h.open("ul", .{});
    for (page.book.stories) |s| {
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
        try h.open("li", .{});
        try h.open("a", .{ .href = try page.story(s), .@"aria-current" = isAt(page, s) });
        try h.text(s.name);
        try h.close("a");
        try h.close("li");
    }
    while (depth > 0) : (depth -= 1) try closeGroup(h);
    try h.close("ul");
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
    try write(&out.writer, .{ .arena = arena, .book = .{ .stories = stories }, .revision = "1", .at = if (selected) |s| s.id else null, .content = if (selected) |s| .{ .story = s } else .empty });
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
        "</ul></details></li></ul>", html[start..std.mem.indexOf(u8, html, "</div>").?]);
    try testing.expect(std.mem.indexOf(u8, html, "<iframe id=\"preview\" title=\"Preview\" src=\"/preview/forms-button--b\">") != null);
}

test "an empty workshop says what to do" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try testing.expect(std.mem.indexOf(u8, try render(state.allocator(), &.{}, null), ".stories.zig") != null);
}
