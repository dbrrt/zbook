//! Every page of zbook as a function of an address and the current stories. It knows nothing about
//! sockets, processes, or files, so that it runs in the server and in a browser alike.
const std = @import("std");
const zbook = @import("zbook");
const protocol = zbook.protocol;
pub const canvas = @import("canvas.zig");
pub const manager = @import("manager.zig");
pub const markdown = @import("markdown.zig");
pub const view = @import("view.zig");
const format = @import("format.zig");
const View = view.View;
const StoryInfo = protocol.StoryInfo;

pub const Reply = struct {
    status: u16 = 200,
    content_type: []const u8 = "text/html; charset=utf-8",
    body: []const u8 = "",
    policy: []const u8 = manager_policy,
    location: ?[]const u8 = null,
};

const manager_policy = "default-src 'none'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'";
/// For pages of zbook's own that sit in a frame.
const inner_policy = "default-src 'none'; style-src 'self'; script-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'self'";
/// A story may run its own scripts, but only zbook may frame it.
const preview_policy = "frame-ancestors 'self'";

/// What there is to show at the moment.
pub const Now = struct {
    /// The last good build. Its stories are in the order of `manager.lessThan`.
    book: ?protocol.Index,
    /// Why the newest sources are not what is being shown.
    problem: ?[]const u8 = null,
    /// Changes whenever anything else here does.
    revision: []const u8,
    renderer: Renderer,
    links: Links = .{},
};

pub const Renderer = struct {
    context: *anyopaque,
    render: *const fn (*anyopaque, std.mem.Allocator, @FieldType(protocol.Request, "render")) error{OutOfMemory}!Rendered,
};

pub const Rendered = union(enum) {
    rendered: @FieldType(protocol.Response, "rendered"),
    problem: struct { text: []const u8, detail: []const u8 = "" },
};

/// How pages point to each other: from the root on a server, and relatively on a static site, which may
/// be anywhere below its host.
pub const Links = struct {
    root: []const u8 = "/",
    /// Static hosts serve a page as the index of a directory.
    tail: []const u8 = "",
};

/// Files that are the same for every project.
pub const files = .{
    .{ "manager.css", "text/css" },
    .{ "notice.css", "text/css" },
    .{ "code.css", "text/css" },
    .{ "theme.js", "text/javascript" },
    .{ "live.js", "text/javascript" },
    .{ "measure.js", "text/javascript" },
    .{ "actions.js", "text/javascript" },
    .{ "manager.js", "text/javascript" },
};

/// The reply lives in `arena`.
pub fn respond(arena: std.mem.Allocator, now: Now, path: []const u8, query: []const u8) error{OutOfMemory}!Reply {
    inline for (files) |file| if (std.mem.eql(u8, path, "/_zbook/" ++ file[0]))
        return .{ .content_type = file[1] ++ "; charset=utf-8", .body = @embedFile(file[0]) };
    if (std.mem.eql(u8, path, "/_zbook/revision")) return plain(200, now.revision);

    const book: protocol.Index = now.book orelse .{ .stories = &.{} };
    const asked = try View.parse(arena, query);
    var page: manager.Page = .{
        .arena = arena,
        .links = now.links,
        .book = book,
        .revision = now.revision,
        .view = try asked.shared(arena, book.globals),
    };
    if (std.mem.eql(u8, path, "/")) {
        for (book.pages) |p| if (std.mem.eql(u8, try manager.pageName(arena, p.path), "index")) return .{ .status = 302, .location = try page.link("page", "index", page.view) };
        if (book.stories.len > 0) return .{ .status = 302, .location = try page.link("story", book.stories[0].id, page.view) };
        page.content = if (now.problem) |p| .{ .problem = p } else .empty;
        return managerPage(arena, 200, page);
    }
    if (std.mem.eql(u8, path, "/search")) {
        page.content = .search;
        page.query = try view.parameter(arena, query, "q") orelse "";
        page.at = try view.parameter(arena, query, "at");
        return managerPage(arena, 200, page);
    }
    if (std.mem.cutPrefix(u8, path, "/story/")) |id| {
        // These pages wait for the story, so a link keeps working once the build does.
        if (find(book.stories, id)) |s| {
            page.view = try asked.changes(arena, s, book.globals);
            page.content = .{ .story = s };
            page.at = s.id;
            // A form without a script sends every argument. The address keeps only the changed ones.
            const final = std.mem.trimStart(u8, try std.fmt.allocPrint(arena, "{f}", .{page.view}), "?");
            if (!std.mem.eql(u8, query, final) and final.len <= max_location)
                return .{ .status = 302, .location = try page.link("story", s.id, page.view) };
        } else if (now.book == null) page.content = .{ .problem = now.problem orelse "" };
        return managerPage(arena, if (page.content == .missing) 404 else 200, page);
    }
    if (std.mem.cutPrefix(u8, path, "/docs/")) |component| {
        page.at = path[1..];
        for (book.stories) |s| if (std.mem.eql(u8, manager.componentOf(s), component)) {
            page.content = .{ .docs = s };
            break;
        };
        if (now.book == null) page.content = .{ .problem = now.problem orelse "" };
        return managerPage(arena, if (page.content == .missing) 404 else 200, page);
    }
    if (std.mem.cutPrefix(u8, path, "/page/")) |name| {
        page.at = path[1..];
        for (book.pages) |p| if (std.mem.eql(u8, try manager.pageName(arena, p.path), name)) {
            page.content = .{ .page = p };
        };
        if (now.book == null) page.content = .{ .problem = now.problem orelse "" };
        return managerPage(arena, if (page.content == .missing) 404 else 200, page);
    }
    if (std.mem.cutPrefix(u8, path, "/preview/")) |id| return preview(arena, now, asked, id);
    if (std.mem.cutPrefix(u8, path, "/html/")) |id| if (find(book.stories, id)) |s| return markup(arena, now, asked, s);
    return plain(404, "Not found\n");
}

fn render(arena: std.mem.Allocator, now: Now, asked: View, id: []const u8) error{OutOfMemory}!Rendered {
    return now.renderer.render(now.renderer.context, arena, .{ .id = id, .args = asked.args, .globals = asked.globals });
}

fn preview(arena: std.mem.Allocator, now: Now, asked: View, id: []const u8) error{OutOfMemory}!Reply {
    var page: Preview = .{ .links = now.links, .revision = now.revision };
    const stale: ?Notice = if (now.problem) |p| .{ .heading = "The stories did not build", .detail = p } else null;
    const book = now.book orelse {
        page.notices = if (stale) |n| &.{n} else &.{};
        return page.reply(arena, 500);
    };
    const s = find(book.stories, id) orelse {
        page.notices = &.{stale orelse .{ .heading = "There is no story with this link" }};
        return page.reply(arena, 404);
    };
    page.head = book.head;
    page.title = try std.fmt.allocPrint(arena, "{s} / {s}", .{ s.title, s.name });
    page.story = s;
    switch (try render(arena, now, asked, id)) {
        .rendered => |rendered| {
            page.html = rendered.html;
            page.over_story = true;
            page.tools = asked.tools;
            var notices: std.ArrayList(Notice) = .empty;
            if (stale) |n| try notices.append(arena, .{ .heading = n.heading, .text = "This is the last version that did.", .detail = n.detail });
            if (rendered.refused.len > 0) try notices.append(arena, try refusals(arena, rendered.refused));
            page.notices = notices.items;
            return page.reply(arena, 200);
        },
        .problem => |p| {
            page.notices = &.{.{ .heading = "This story did not render", .text = p.text, .detail = p.detail }};
            return page.reply(arena, 500);
        },
    }
}

/// The story's HTML as text.
fn markup(arena: std.mem.Allocator, now: Now, asked: View, s: StoryInfo) error{OutOfMemory}!Reply {
    const text = switch (try render(arena, now, asked, s.id)) {
        .rendered => |rendered| try format.html(arena, rendered.html),
        .problem => |p| p.text,
    };
    var out: std.Io.Writer.Allocating = .init(arena);
    writeMarkup(&out.writer, now, text) catch return error.OutOfMemory;
    return .{ .body = out.written(), .policy = inner_policy };
}

fn writeMarkup(out: *std.Io.Writer, now: Now, text: []const u8) zbook.Html.Error!void {
    var h: zbook.Html = .init(out);
    try manager.begin(&h, now.links, "HTML", "code.css");
    try manager.liveScript(&h, now.links, now.revision);
    try h.close("head");
    try h.open("body", .{});
    try h.open("pre", .{ .tabindex = 0 });
    try h.text("\n");
    try h.text(text);
    try h.close("pre");
    try h.close("body");
    try h.close("html");
}

/// Longer addresses do not fit into the server's response head.
const max_location = 8 * 1024;

fn refusals(arena: std.mem.Allocator, refused: []const protocol.Refusal) error{OutOfMemory}!Notice {
    var lines: std.ArrayList(u8) = .empty;
    for (refused) |r| try lines.print(arena, "{s}: {s}\n", .{ r.name, r.reason });
    return .{ .heading = "Some arguments in the address were not used", .text = "The story's own values are shown instead.", .detail = lines.items };
}

pub fn find(stories: []const StoryInfo, id: []const u8) ?StoryInfo {
    for (stories) |s| if (std.mem.eql(u8, s.id, id)) return s;
    return null;
}

fn managerPage(arena: std.mem.Allocator, status: u16, page: manager.Page) error{OutOfMemory}!Reply {
    var out: std.Io.Writer.Allocating = .init(arena);
    manager.write(&out.writer, page) catch return plain(500, "The page could not be written; a title may be nested too deeply\n");
    return .{ .status = status, .body = out.written() };
}

const Notice = struct {
    heading: []const u8,
    text: []const u8 = "",
    /// Shown as it is, such as compiler output.
    detail: []const u8 = "",
};

const Preview = struct {
    links: Links,
    title: []const u8 = "zbook",
    revision: []const u8,
    head: []const u8 = "",
    tools: []const protocol.Setting = &.{},
    story: ?StoryInfo = null,
    html: []const u8 = "",
    notices: []const Notice = &.{},
    /// Whether there is a story under the notices.
    over_story: bool = false,

    fn reply(p: Preview, arena: std.mem.Allocator, status: u16) error{OutOfMemory}!Reply {
        var out: std.Io.Writer.Allocating = .init(arena);
        p.write(&out.writer) catch return error.OutOfMemory;
        return .{ .status = status, .body = out.written(), .policy = preview_policy };
    }

    fn write(p: Preview, out: *std.Io.Writer) zbook.Html.Error!void {
        var h: zbook.Html = .init(out);
        try manager.begin(&h, p.links, p.title, null);
        try manager.liveScript(&h, p.links, p.revision);
        try h.markup(zbook.raw(p.head));
        if (p.story) |s| {
            try canvas.write(&h, p.links, p.tools, s.canvas);
            if (s.actions.len > 0) {
                try h.out.writeAll("<script defer src=\"");
                try zbook.escape(h.out, p.links.root);
                try h.out.writeAll("_zbook/actions.js\" data-events=\"");
                for (s.actions, 0..) |name, i| {
                    if (i > 0) try h.out.writeByte(' ');
                    try zbook.escape(h.out, name);
                }
                try h.out.writeAll("\"></script>");
            }
        }
        try h.close("head");
        try h.open("body", .{});
        try h.markup(zbook.raw(p.html));
        if (p.notices.len > 0) try p.writeNotices(&h);
        try h.close("body");
        try h.close("html");
    }

    /// The shadow root keeps the story's styles out of the notices, and the other way around.
    fn writeNotices(p: Preview, h: *zbook.Html) zbook.Html.Error!void {
        try h.open("zbook-notice", .{});
        try h.open("template", .{ .shadowrootmode = "open" });
        try manager.stylesheet(h, p.links, "notice.css");
        try h.open("div", .{ .role = "alert", .class = if (p.over_story) "over" else null });
        for (p.notices) |n| {
            try h.open("details", .{ .open = true });
            try h.element("summary", .{}, n.heading);
            if (n.text.len > 0) try h.element("p", .{}, n.text);
            if (n.detail.len > 0) try h.element("pre", .{ .tabindex = 0 }, n.detail);
            try h.close("details");
        }
        try h.close("div");
        try h.close("template");
        try h.close("zbook-notice");
    }
};

fn plain(status: u16, body: []const u8) Reply {
    return .{ .status = status, .content_type = "text/plain; charset=utf-8", .body = body };
}

test {
    _ = canvas;
    _ = format;
    _ = manager;
    _ = markdown;
    _ = view;
    _ = @import("search.zig");
}
