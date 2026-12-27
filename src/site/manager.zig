//! The page around the preview: a sidebar with every story, and a frame showing the selected one.
const std = @import("std");
const zbook = @import("zbook");
const Html = zbook.Html;
const canvas = @import("canvas.zig");
const grid = @import("grid.zig");
const markdown = @import("markdown.zig");
const steps = @import("steps.zig");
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
    /// What to mark in the sidebar: the id of a story, "docs/<component>", or "page/<name>".
    at: ?[]const u8 = null,
    /// What to search for. The sidebar lists what matches.
    query: []const u8 = "",

    pub const Content = union(enum) {
        story: StoryInfo,
        /// The story many times, for what is named in `by`.
        grid: struct { story: StoryInfo, by: []const []const u8 },
        /// Everything about a component, given by its first story.
        docs: StoryInfo,
        /// A Markdown file.
        page: protocol.File,
        /// Every component, as a card with its first story.
        catalog,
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
        if (page.links.variants) |v| {
            const query = try std.fmt.allocPrint(page.arena, "{f}", .{view});
            if (query.len > 0) return v.link(page.links, try std.fmt.allocPrint(page.arena, "/" ++ kind ++ "/{s}", .{id}), query[1..]);
        }
        return std.fmt.allocPrint(page.arena, "{s}" ++ kind ++ "/{s}{s}{f}", .{ page.links.root, id, page.links.tail, view });
    }

    /// The catalog of components.
    pub fn catalogLink(page: Page) error{OutOfMemory}![]const u8 {
        const view = try page.view.shared(page.arena, page.book.globals);
        if (page.links.variants) |v| {
            const query = try std.fmt.allocPrint(page.arena, "{f}", .{view});
            if (query.len > 0) return v.link(page.links, "/components", query[1..]);
        }
        return std.fmt.allocPrint(page.arena, "{s}components{s}{f}", .{ page.links.root, page.links.tail, view });
    }

    fn homeLink(page: Page) error{OutOfMemory}![]const u8 {
        for (page.book.pages) |file| if (std.mem.eql(u8, try pageName(page.arena, file.path), "index"))
            return page.link("page", "index", try page.view.shared(page.arena, page.book.globals));
        if (page.book.stories.len > 0) return page.story(page.book.stories[0]);
        return std.fmt.allocPrint(page.arena, "{s}", .{page.links.root});
    }

    /// The story as it is, with the choices that move along.
    fn story(page: Page, s: StoryInfo) error{OutOfMemory}![]const u8 {
        return page.link("story", s.id, try page.view.shared(page.arena, page.book.globals));
    }
};

/// The part of a story's id that all stories of its component share.
pub fn componentOf(s: StoryInfo) []const u8 {
    return s.id[0 .. std.mem.indexOf(u8, s.id, "--") orelse s.id.len];
}

/// "src/guides/Getting started.md" becomes "guides-getting-started": the directory of the stories is the
/// same for all pages.
pub fn pageName(arena: std.mem.Allocator, path: []const u8) error{OutOfMemory}![]const u8 {
    const inside = if (std.mem.indexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
    return markdown.slug(arena, std.mem.cutSuffix(u8, inside, ".md") orelse inside);
}

fn pageTitle(file: protocol.File) []const u8 {
    return markdown.heading1(file.text) orelse std.fs.path.stem(file.path);
}

fn isLanding(page: Page) Error!bool {
    return switch (page.content) {
        .page => |file| std.mem.eql(u8, try pageName(page.arena, file.path), "index"),
        else => false,
    };
}

fn lastPart(title: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, title, '/')) |i| std.mem.trim(u8, title[i + 1 ..], " ") else title;
}

fn groupOf(title: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, title, '/')) |i| std.mem.trim(u8, title[0..i], " ") else "Components";
}

/// The first paragraph after the opening heading, used as the landing lede.
fn firstParagraph(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var seen_heading = false;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "# ")) {
            seen_heading = true;
            continue;
        }
        if (!seen_heading) continue;
        if (line[0] == '#' or line[0] == '-' or line[0] == '*' or std.mem.startsWith(u8, line, "{{story")) return null;
        return line;
    }
    return null;
}

fn afterHeading(text: []const u8) []const u8 {
    var rest = text;
    while (rest.len > 0) {
        const line_end = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
        const line = std.mem.trim(u8, rest[0..line_end], " \r");
        const next = if (line_end < rest.len) rest[line_end + 1 ..] else rest[rest.len..];
        if (line.len == 0) {
            rest = next;
            continue;
        }
        if (std.mem.startsWith(u8, line, "# ")) return skipParagraph(next);
        return text;
    }
    return text;
}

fn skipParagraph(text: []const u8) []const u8 {
    var rest = text;
    var started = false;
    while (rest.len > 0) {
        const line_end = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
        const line = std.mem.trim(u8, rest[0..line_end], " \r");
        const next = if (line_end < rest.len) rest[line_end + 1 ..] else rest[rest.len..];
        if (line.len == 0) {
            if (started) return next;
            rest = next;
            continue;
        }
        started = true;
        rest = next;
    }
    return rest;
}

fn top(h: *Html, page: Page) Error!void {
    try h.open("header", .{ .class = "top" });
    try h.open("a", .{ .class = "brand", .href = try page.homeLink() });
    if (page.book.brand.logo) |logo| try h.open("img", .{ .src = try std.fmt.allocPrint(page.arena, "{s}assets/{s}", .{ page.links.root, logo }), .alt = "" });
    try h.text(page.book.brand.name);
    try h.close("a");
    try h.open("nav", .{ .class = "links", .@"aria-label" = "Site" });
    try h.element("a", .{ .href = try page.homeLink(), .@"aria-current" = "page" }, "Home");
    try h.element("a", .{ .href = try page.catalogLink() }, "Components");
    try h.close("nav");
    try h.open("label", .{ .class = "look" });
    try h.text("Look ");
    try h.open("select", .{ .id = "theme" });
    for ([_][2][]const u8{ .{ "", "As the system" }, .{ "light", "Light" }, .{ "dark", "Dark" } }) |x| try h.element("option", .{ .value = x[0] }, x[1]);
    try h.close("select");
    try h.close("label");
    try h.close("header");
}

fn landingPage(h: *Html, page: Page, file: protocol.File) Error!void {
    try h.open("section", .{ .class = "hero" });
    try h.element("h1", .{}, page.book.brand.name);
    if (firstParagraph(file.text)) |lede| try h.element("p", .{ .class = "lede" }, lede) else if (markdown.heading1(file.text)) |heading| try h.element("p", .{ .class = "lede" }, heading);
    try h.open("div", .{ .class = "actions" });
    if (page.book.stories.len > 0) try h.element("a", .{ .class = "primary", .href = try page.story(page.book.stories[0]) }, "Get started");
    try h.element("a", .{ .class = "secondary", .href = try page.catalogLink() }, "Browse components");
    try h.close("div");
    try h.open("div", .{ .class = "hero-cards" });
    var shown: usize = 0;
    var previous: []const u8 = "";
    for (page.book.stories) |s| {
        const component = componentOf(s);
        if (std.mem.eql(u8, component, previous)) continue;
        previous = component;
        try shot(h, page, s, lastPart(s.title), false, false);
        shown += 1;
        if (shown == 6) break;
    }
    try h.close("div");
    try h.close("section");
    try h.open("article", .{});
    try prose(h, page, afterHeading(file.text));
    try h.close("article");
}

fn catalog(h: *Html, page: Page) Error!void {
    try h.open("div", .{ .class = "browse" });
    try h.open("div", .{ .class = "intro" });
    try h.element("h1", .{}, "Browse the library");
    try h.element("p", .{}, "Every component, with a story for each variant, state, and pattern.");
    try h.open("div", .{ .class = "actions" });
    if (page.book.stories.len > 0) try h.element("a", .{ .class = "primary", .href = try page.story(page.book.stories[0]) }, "Open a story");
    try h.element("a", .{ .class = "secondary", .href = try page.homeLink() }, "Home");
    try h.close("div");
    try h.close("div");
    var previous_group: []const u8 = "";
    var previous_component: []const u8 = "";
    var open_cards = false;
    for (page.book.stories) |s| {
        const component = componentOf(s);
        if (std.mem.eql(u8, component, previous_component)) continue;
        previous_component = component;
        const group = groupOf(s.title);
        if (!std.mem.eql(u8, group, previous_group)) {
            if (open_cards) try h.close("div");
            try h.element("h2", .{}, group);
            try h.open("div", .{ .class = "cards" });
            previous_group = group;
            open_cards = true;
        }
        try shot(h, page, s, lastPart(s.title), false, false);
    }
    if (open_cards) try h.close("div");
    if (page.book.stories.len == 0) try h.element("p", .{ .class = "empty" }, "No stories yet. Add a file that ends in .stories.zig.");
    try h.close("div");
}

/// A story in the rounded container used on the catalog and the docs.
fn shot(h: *Html, page: Page, s: StoryInfo, caption: []const u8, hero: bool, grow: bool) Error!void {
    const docs_link = try page.link("docs", componentOf(s), try page.view.shared(page.arena, page.book.globals));
    try h.open("figure", .{ .class = if (hero) "preview hero-shot" else "preview", .id = if (hero) s.id else null });
    try h.open("div", .{ .class = "stage" });
    try h.open("iframe", .{
        .class = if (grow) "embedded" else null,
        .title = try std.fmt.allocPrint(page.arena, "{s} / {s}", .{ s.title, s.name }),
        .src = try page.link("preview", s.id, page.view),
        .loading = "lazy",
    });
    try h.close("iframe");
    try h.element("a", .{ .class = "cover", .href = docs_link, .@"aria-label" = caption }, "");
    try h.close("div");
    try h.open("figcaption", .{});
    try h.element("a", .{ .href = docs_link }, caption);
    try h.close("figcaption");
    try h.close("figure");
}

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

/// Reloads the page when `revision` is no longer the newest. A static site has no revision; there, this
/// starts what answers for the server.
pub fn liveScript(h: *Html, links: Links, revision: []const u8) Html.Error!void {
    if (revision.len == 0) return if (links.interactive) script(h, links, "static.js");
    try h.out.writeAll("<script defer data-revision=\"");
    try zbook.escape(h.out, revision);
    try h.out.writeAll("\" src=\"");
    try zbook.escape(h.out, links.root);
    try h.out.writeAll("_zbook/live.js\"></script>");
}

pub fn write(out: *std.Io.Writer, page: Page) Error!void {
    var h: Html = .init(out);
    const title = switch (page.content) {
        .story => |x| try std.fmt.allocPrint(page.arena, "{s} / {s} - {s}", .{ x.title, x.name, page.book.brand.name }),
        .grid => |x| try std.fmt.allocPrint(page.arena, "{s} / {s}, compared - {s}", .{ x.story.title, x.story.name, page.book.brand.name }),
        .docs => |x| try std.fmt.allocPrint(page.arena, "{s} - {s}", .{ x.title, page.book.brand.name }),
        .page => |x| try std.fmt.allocPrint(page.arena, "{s} - {s}", .{ pageTitle(x), page.book.brand.name }),
        .catalog => try std.fmt.allocPrint(page.arena, "Components - {s}", .{page.book.brand.name}),
        else => page.book.brand.name,
    };
    try begin(&h, page.links, title, "manager.css");
    try liveScript(&h, page.links, page.revision);
    try script(&h, page.links, "manager.js");
    if (page.content == .story and page.links.interactive) try script(&h, page.links, "editor.js");
    if (page.content == .grid) try script(&h, page.links, "grid.js");
    try h.close("head");
    const landing = try isLanding(page);
    try h.open("body", .{ .class = if (landing) "landing" else if (page.content == .catalog) "catalog" else null });

    if (landing) try top(&h, page);

    const found = try search.find(page.arena, page.book.stories, page.query);
    if (!landing) {
        // Only small screens hide the sidebar, and only they show this.
        try h.element("button", .{ .class = "menu", .popovertarget = "sidebar" }, "Stories");
        try h.open("nav", .{ .id = "sidebar", .popover = "auto", .@"aria-label" = "Stories" });
        try h.open("a", .{ .class = "brand", .href = try page.homeLink() });
        if (page.book.brand.logo) |logo| try h.open("img", .{ .src = try std.fmt.allocPrint(page.arena, "{s}assets/{s}", .{ page.links.root, logo }), .alt = "" });
        try h.text(page.book.brand.name);
        try h.close("a");
        if (page.links.interactive) {
            try h.open("search", .{});
            try h.open("form", .{ .id = "search", .action = try std.fmt.allocPrint(page.arena, "{s}search{s}", .{ page.links.root, page.links.tail }) });
            try h.open("input", .{ .type = "search", .name = "q", .value = page.query, .placeholder = "Press / to search", .@"aria-label" = "Search stories", .autocomplete = "off" });
            try h.close("form");
            try h.close("search");
        }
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
    }

    try h.open("main", .{});
    switch (page.content) {
        .story => |s| {
            const preview = try page.link("preview", s.id, page.view);
            try h.open("header", .{});
            try h.open("h1", .{});
            try h.print("{s} / {s}", .{ s.title, s.name });
            try h.close("h1");
            if (page.links.interactive) for (page.book.globals) |g| try choice(&h, page, "global", g, page.view.global(g.name) orelse g.options[0]);
            if (page.links.interactive) for (canvas.tools) |t| try choice(&h, page, "view", t, page.view.tool(t.name) orelse canvas.default(t, s.canvas));
            if (page.links.interactive) try h.element("button", .{ .form = "view" }, "Apply");
            if (page.links.interactive) try h.element("a", .{ .href = try grid.start(page, s) }, "Compare");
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
        .grid => |g| try grid.write(&h, page, g.story, g.by),
        .docs => |s| try docs(&h, page, s),
        .catalog => try catalog(&h, page),
        .page => |file| if (landing) try landingPage(&h, page, file) else {
            try h.open("article", .{});
            try prose(&h, page, file.text);
            try h.close("article");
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
    try h.open("select", .{ .id = name, .name = name, .form = "view", .title = g.name });
    const listed = for (g.options) |option| {
        if (std.mem.eql(u8, option, chosen)) break true;
    } else false;
    // A size that only this story or this address uses.
    if (!listed) try h.element("option", .{ .selected = true }, chosen);
    for (g.options) |option| try h.element("option", .{ .selected = std.mem.eql(u8, option, chosen) }, option);
    try h.close("select");
    try h.close("label");
}

/// Writes Markdown, with stories in frames.
fn prose(h: *Html, page: Page, source: []const u8) Error!void {
    return markdown.write(page.arena, h, source, .{ .context = &page, .embed = embed, .address = address });
}

fn embed(context: *const anyopaque, h: *Html, reference: []const u8) Html.Error!void {
    const page: *const Page = @ptrCast(@alignCast(context));
    return frame(h, page.*, reference) catch error.WriteFailed;
}

/// A story in a page of text. `reference` is its id, and a query to change it.
fn frame(h: *Html, page: Page, reference: []const u8) Error!void {
    const question = std.mem.indexOfScalar(u8, reference, '?') orelse reference.len;
    const id = reference[0..question];
    var view = try View.parse(page.arena, std.mem.trimStart(u8, reference[question..], "?"));
    // The choices in the address of the page apply to every story on it.
    if (view.globals.len == 0) view.globals = page.view.globals;
    const s = @import("site.zig").find(page.book.stories, id);
    const size = canvas.size(if (s) |x| canvas.default(canvas.tools[0], x.canvas) else "full");
    try h.open("figure", .{ .class = "preview" });
    try h.open("div", .{ .class = "stage" });
    try h.open("iframe", .{
        .class = "embedded",
        .title = if (s) |x| try std.fmt.allocPrint(page.arena, "{s} / {s}", .{ x.title, x.name }) else id,
        .src = try page.link("preview", id, view),
        .loading = "lazy",
        .width = if (size) |x| x.width else null,
    });
    try h.close("iframe");
    try h.close("div");
    if (s) |story_info| {
        try h.open("figcaption", .{});
        try h.element("a", .{ .href = try page.story(story_info) }, story_info.name);
        try h.close("figcaption");
    }
    try h.close("figure");
}

fn address(context: *const anyopaque, target: []const u8) Html.Error![]const u8 {
    const page: *const Page = @ptrCast(@alignCast(context));
    const shared = page.view.shared(page.arena, page.book.globals) catch return error.WriteFailed;
    inline for (.{ "story", "docs", "page" }) |kind| if (std.mem.cutPrefix(u8, target, kind ++ ":")) |rest| {
        const question = std.mem.indexOfScalar(u8, rest, '?') orelse rest.len;
        var view = View.parse(page.arena, std.mem.trimStart(u8, rest[question..], "?")) catch return error.WriteFailed;
        if (view.globals.len == 0) view.globals = shared.globals;
        return page.link(kind, rest[0..question], view) catch error.WriteFailed;
    };
    if (std.mem.cutPrefix(u8, target, "/assets/")) |rest| return std.fmt.allocPrint(page.arena, "{s}assets/{s}", .{ page.links.root, rest }) catch error.WriteFailed;
    return target;
}

fn docs(h: *Html, page: Page, first: StoryInfo) Error!void {
    try h.open("article", .{});
    try h.element("h1", .{}, lastPart(first.title));
    try prose(h, page, first.about);
    try shot(h, page, first, first.name, true, true);
    if (first.source) |source| {
        try h.open("details", .{});
        try h.element("summary", .{}, "Source");
        try h.element("pre", .{ .tabindex = 0 }, source.code);
        try h.close("details");
    }
    if (first.args.len > 0) {
        try h.element("h2", .{ .id = "arguments" }, "Arguments");
        try h.open("table", .{});
        try h.open("thead", .{});
        try h.open("tr", .{});
        for ([_][]const u8{ "Name", "Type", "Default", "Description" }) |name| try h.element("th", .{ .scope = "col" }, name);
        try h.close("tr");
        try h.close("thead");
        try h.open("tbody", .{});
        for (first.args) |arg| {
            try h.open("tr", .{});
            try h.open("th", .{ .scope = "row" });
            try h.element("code", .{}, arg.name);
            try h.close("th");
            try h.open("td", .{});
            try h.element("code", .{}, if (arg.written) |w| w.type else if (arg.note.len > 0) arg.note else @tagName(arg.type));
            if (arg.options.len > 0) {
                try h.open("small", .{});
                for (arg.options, 0..) |option, i| try h.print("{s}{s}", .{ if (i == 0) "" else ", ", option });
                try h.close("small");
            }
            try h.close("td");
            try h.open("td", .{});
            // Without the source, the first story's value is not a default and would mislead.
            const default = if (arg.written) |w| w.default else "";
            if (default.len > 0) try h.element("code", .{}, default) else try h.text(if (arg.written != null) "Required" else "");
            try h.close("td");
            try h.open("td", .{});
            try prose(h, page, arg.description);
            try h.close("td");
            try h.close("tr");
        }
        try h.close("tbody");
        try h.close("table");
    }
    for (page.book.stories) |s| if (std.mem.eql(u8, componentOf(s), componentOf(first))) {
        if (std.mem.eql(u8, s.id, first.id)) continue;
        try h.open("h2", .{ .id = s.id });
        try h.element("a", .{ .href = try page.story(s) }, s.name);
        try h.close("h2");
        try prose(h, page, s.description);
        try shot(h, page, s, s.name, false, true);
        if (s.source) |source| {
            try h.open("details", .{});
            try h.element("summary", .{}, "Source");
            try h.element("pre", .{ .tabindex = 0 }, source.code);
            try h.close("details");
        }
    };
    try h.close("article");
}

const tabs = [_][2][]const u8{ .{ "arguments", "Arguments" }, .{ "actions", "Actions" }, .{ "steps", "Steps" }, .{ "accessibility", "Accessibility" }, .{ "source", "Source" }, .{ "html", "HTML" } };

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

    try h.open("div", .{ .class = "panel", .@"data-panel" = "steps" });
    if (s.steps.len == 0) try h.element("p", .{ .class = "note" }, "This story has no steps.") else {
        try h.open("p", .{ .class = "note" });
        try h.element("button", .{ .type = "button", .id = "run-steps" }, "Run");
        try h.text(" ");
        try h.element("span", .{ .role = "status", .id = "steps-result" }, "");
        try h.close("p");
        try h.open("ol", .{ .id = "steps" });
        for (s.steps) |step| {
            try h.open("li", .{});
            var words: std.Io.Writer.Allocating = .init(page.arena);
            try steps.write(&words.writer, step);
            try h.text(words.written());
            try h.close("li");
        }
        try h.close("ol");
    }
    try h.close("div");

    try h.open("div", .{ .class = "panel", .@"data-panel" = "accessibility", .@"data-root" = page.links.root });
    try h.open("noscript", .{});
    try h.element("p", .{ .class = "note" }, "Checking the preview needs JavaScript.");
    try h.close("noscript");
    try h.element("p", .{ .class = "note", .id = "accessibility-result", .role = "status" }, "");
    try h.element("ul", .{ .id = "accessibility", .@"data-ignored" = try std.mem.join(page.arena, " ", s.ignored_rules) }, "");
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
    if (!page.links.interactive) return h.element("p", .{ .class = "note" }, "This copy of the site was built without controls.");
    const action = try page.link("story", s.id, .{});
    try h.open("form", .{ .id = "view", .class = "controls", .action = action, .@"aria-label" = "Arguments" });
    try h.open("header", .{});
    try h.element("h2", .{}, "Arguments");
    if (page.view.args.len > 0) try h.element("a", .{ .href = try page.story(s) }, "Reset");
    try h.element("button", .{}, "Apply");
    try h.close("header");
    var group: []const u8 = "";
    for (try grouped(page.arena, s.args), 0..) |arg, i| {
        if (!std.mem.eql(u8, arg.group, group)) try h.element("h3", .{}, arg.group);
        group = arg.group;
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
        try control(page.arena, h, arg, id, name, value);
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

/// Arguments without a group first, then each group where it first appears.
fn grouped(arena: std.mem.Allocator, args: []const protocol.Arg) error{OutOfMemory}![]const protocol.Arg {
    var groups: std.StringArrayHashMapUnmanaged(void) = .empty;
    try groups.put(arena, "", {});
    for (args) |arg| try groups.put(arena, arg.group, {});
    var list: std.ArrayList(protocol.Arg) = try .initCapacity(arena, args.len);
    for (groups.keys()) |group| for (args) |arg| if (std.mem.eql(u8, arg.group, group)) list.appendAssumeCapacity(arg);
    return list.items;
}

/// Browsers replace a value that these inputs cannot hold, which would change the story.
fn holds(control_kind: @FieldType(protocol.Arg, "control"), text: []const u8) bool {
    return switch (control_kind) {
        .color => text.len == 0 or text.len == 7 and text[0] == '#' and for (text[1..]) |c| {
            if (!std.ascii.isHex(c)) break false;
        } else true,
        .date => text.len == 0 or text.len == 10 and text[4] == '-' and text[7] == '-' and for (text) |c| {
            if (c != '-' and !std.ascii.isDigit(c)) break false;
        } else true,
        .range, .usual => true,
    };
}

fn described(arg: protocol.Arg) ?[]const u8 {
    return if (arg.description.len > 0) arg.description else null;
}

fn control(arena: std.mem.Allocator, h: *Html, arg: protocol.Arg, id: []const u8, name: []const u8, value: ?[]const u8) Error!void {
    const text = value orelse "";
    if (arg.control != .usual and holds(arg.control, text)) switch (arg.control) {
        .usual => unreachable,
        .color => return h.open("input", .{ .type = "color", .id = id, .name = name, .value = if (text.len > 0) text else "#000000" }),
        .date => return h.open("input", .{ .type = "date", .id = id, .name = name, .value = text }),
        .range => {
            try h.open("input", .{ .type = "range", .id = id, .name = name, .value = text, .min = arg.min, .max = arg.max, .step = arg.step });
            return h.element("output", .{ .@"for" = id }, text);
        },
    };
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
        .json => {
            try h.open("zbook-json", .{ .@"data-item" = arg.item, .@"data-start" = arg.start, .@"data-options" = if (arg.options.len > 0) try std.json.Stringify.valueAlloc(arena, arg.options, .{}) else null });
            try h.open("textarea", .{ .id = id, .name = name, .rows = 2, .spellcheck = "false" });
            try h.text("\n");
            try h.text(text);
            try h.close("textarea");
            try h.close("zbook-json");
        },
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
    if (page.links.interactive) for (page.book.stories) |s| for (s.tags) |tag| try tags.put(page.arena, tag, {});
    if (tags.count() > 0) {
        try h.open("p", .{ .class = "tags" });
        for (tags.keys()) |tag| {
            const link = try std.fmt.allocPrint(page.arena, "{s}search{s}?q=tag:{s}", .{ page.links.root, page.links.tail, try encoded(page.arena, tag) });
            try h.element("a", .{ .href = link, .@"data-tag" = tag }, tag);
        }
        try h.close("p");
    }
    if (std.mem.trim(u8, page.query, " ").len == 0) {
        try pages(h, page);
        return tree(h, page);
    }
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

fn pages(h: *Html, page: Page) Error!void {
    try h.open("ul", .{ .class = "pages" });
    try h.open("li", .{});
    try h.open("a", .{ .href = try page.catalogLink(), .@"aria-current" = if (page.content == .catalog) @as(?[]const u8, "page") else null });
    try h.text("Components");
    try h.close("a");
    try h.close("li");
    for (page.book.pages) |file| {
        const name = try pageName(page.arena, file.path);
        const current = if (page.at) |at| std.mem.eql(u8, std.mem.cutPrefix(u8, at, "page/") orelse "", name) else false;
        try h.open("li", .{});
        try h.open("a", .{ .href = try page.link("page", name, try page.view.shared(page.arena, page.book.globals)), .@"aria-current" = if (current) @as(?[]const u8, "page") else null });
        try h.text(pageTitle(file));
        try h.close("a");
        try h.close("li");
    }
    try h.close("ul");
}

fn hidden(h: *Html, page: Page, comptime name: []const u8, setting: protocol.Setting) Error!void {
    try h.open("input", .{ .type = "hidden", .form = "search", .name = try std.fmt.allocPrint(page.arena, name, .{setting.name}), .value = setting.value });
}

pub fn encoded(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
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
            const component = componentOf(s);
            const current = if (page.at) |at| std.mem.eql(u8, std.mem.cutPrefix(u8, at, "docs/") orelse "", component) else false;
            try h.open("li", .{});
            try h.element("a", .{
                .class = "docs",
                .href = try page.link("docs", component, try page.view.shared(page.arena, page.book.globals)),
                .@"aria-current" = if (current) @as(?[]const u8, "page") else null,
            }, "Docs");
            try h.close("li");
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
    try testing.expect(std.mem.indexOf(u8, html, "<a href=\"/components\">Components</a>") != null);
    const start = std.mem.indexOf(u8, html, "<ul><li><details open>").?;
    try testing.expectEqualStrings("<ul>" ++
        "<li><details open><summary>Card</summary><ul><li><a class=\"docs\" href=\"/docs/card\">Docs</a></li><li><a href=\"/story/card--a\">A</a></li></ul></details></li>" ++
        "<li><details open><summary>Forms</summary><ul><li><a class=\"docs\" href=\"/docs/forms\">Docs</a></li><li><a href=\"/story/forms--x\">X</a></li>" ++
        "<li><details open><summary>Button</summary><ul><li><a class=\"docs\" href=\"/docs/forms-button\">Docs</a></li><li><a href=\"/story/forms-button--b\" aria-current=\"page\">B</a></li>" ++
        "<li><a href=\"/story/forms-button--c\">&lt;C&gt;</a></li></ul></details></li>" ++
        "<li><details open><summary>Button Extra</summary><ul><li><a class=\"docs\" href=\"/docs/forms-button-extra\">Docs</a></li><li><a href=\"/story/forms-button-extra--e\">E</a></li></ul></details></li>" ++
        "</ul></details></li></ul>", html[start..std.mem.indexOf(u8, html, "</div>").?]);
    try testing.expect(std.mem.indexOf(u8, html, "<iframe id=\"preview\" title=\"Preview\" src=\"/preview/forms-button--b\">") != null);
}

test "an empty workshop says what to do" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try testing.expect(std.mem.indexOf(u8, try render(state.allocator(), &.{}, null), ".stories.zig") != null);
}

test "the landing and the catalog put each component in a container" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const stories = [_]StoryInfo{
        .{ .id = "forms-button--primary", .title = "Forms/Button", .name = "Primary" },
        .{ .id = "layout-card--usual", .title = "Layout/Card", .name = "Usual" },
    };
    const files = [_]protocol.File{.{ .path = "src/index.md", .text = "# zbook examples\n\nSmall components that show what a story can do.\n" }};
    var landing: std.Io.Writer.Allocating = .init(state.allocator());
    try write(&landing.writer, .{
        .arena = state.allocator(),
        .book = .{ .stories = &stories, .pages = &files, .brand = .{ .name = "zbook examples" } },
        .revision = "1",
        .at = "page/index",
        .content = .{ .page = files[0] },
    });
    try testing.expect(std.mem.indexOf(u8, landing.written(), "class=\"landing\"") != null);
    try testing.expect(std.mem.indexOf(u8, landing.written(), "Browse components") != null);
    try testing.expect(std.mem.indexOf(u8, landing.written(), "class=\"preview\"") != null);
    try testing.expect(std.mem.indexOf(u8, landing.written(), "/preview/forms-button--primary") != null);

    var listed: std.Io.Writer.Allocating = .init(state.allocator());
    try write(&listed.writer, .{
        .arena = state.allocator(),
        .book = .{ .stories = &stories, .pages = &files, .brand = .{ .name = "zbook examples" } },
        .revision = "1",
        .at = "components",
        .content = .catalog,
    });
    try testing.expect(std.mem.indexOf(u8, listed.written(), "Browse the library") != null);
    try testing.expect(std.mem.indexOf(u8, listed.written(), ">Forms</h2>") != null);
    try testing.expect(std.mem.indexOf(u8, listed.written(), ">Button</a>") != null);
    try testing.expect(std.mem.indexOf(u8, listed.written(), "class=\"preview\"") != null);
}
