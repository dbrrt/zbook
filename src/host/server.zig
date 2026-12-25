//! Answers the browser. `respond` holds the routes and knows nothing about sockets; `run` connects it
//! to bolt.
const std = @import("std");
const bolt = @import("bolt");
const zbook = @import("zbook");
const assets = @import("assets.zig");
const canvas = @import("canvas.zig");
const manager = @import("manager.zig");
const Renderer = @import("Renderer.zig");
const Workshop = @import("Workshop.zig");
const project = @import("project.zig");
const view_of = @import("view.zig");
const View = view_of.View;
const StoryInfo = zbook.protocol.StoryInfo;

pub const Reply = struct {
    status: u16 = 200,
    content_type: []const u8 = "text/html; charset=utf-8",
    body: []const u8 = "",
    policy: []const u8 = manager_policy,
    location: ?[]const u8 = null,
};

const manager_policy = "default-src 'none'; style-src 'self'; script-src 'self'; connect-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'";
/// Applies to an asset that is opened by itself, such as an SVG image with a script inside.
const asset_policy = "default-src 'none'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; font-src 'self'; media-src 'self'; sandbox; frame-ancestors 'self'";
/// A story may run its own scripts, but only zbook may frame it.
const preview_policy = "frame-ancestors 'self'";

pub const Site = struct {
    workshop: *Workshop,
    /// Tells this run of zbook from earlier ones, so that pages left open notice a restart.
    session: u32 = 0,

    /// The reply lives in `arena`. `host` is the request's Host header.
    pub fn respond(site: Site, arena: std.mem.Allocator, method: bolt.Method, path: []const u8, query: []const u8, host: ?[]const u8) error{OutOfMemory}!Reply {
        // Stops other websites from reaching this server through a DNS name they control.
        if (!isLocal(host orelse "")) return plain(403, "zbook answers only to localhost\n");
        if (method != .GET and method != .HEAD) return plain(405, "Method not allowed\n");
        inline for (.{
            .{ "manager.css", "text/css" },
            .{ "notice.css", "text/css" },
            .{ "live.js", "text/javascript" },
            .{ "measure.js", "text/javascript" },
            .{ "manager.js", "text/javascript" },
        }) |file| if (std.mem.eql(u8, path, "/_zbook/" ++ file[0]))
            return .{ .content_type = file[1] ++ "; charset=utf-8", .body = @embedFile(file[0]) };

        const now = try site.workshop.view(arena);
        defer site.workshop.release(now);
        const revision = try std.fmt.allocPrint(arena, "{x}-{d}", .{ site.session, now.revision });
        if (std.mem.eql(u8, path, "/_zbook/revision")) return plain(200, revision);

        if (std.mem.cutPrefix(u8, path, "/assets/")) |name| if (now.build) |b| if (b.assets) |directory| {
            const file = try assets.read(arena, site.workshop.io, directory, name) orelse return plain(404, "Not found\n");
            return .{ .content_type = file.content_type, .body = file.body, .policy = asset_policy };
        };

        const stories = if (now.build) |b| b.stories else &.{};
        const globals = if (now.build) |b| b.globals else &.{};
        const view = try View.parse(arena, query);
        var page: manager.Page = .{ .arena = arena, .stories = stories, .globals = globals, .revision = revision, .view = try view.shared(arena, globals) };
        if (std.mem.eql(u8, path, "/")) {
            if (stories.len > 0) return .{ .status = 302, .location = try std.fmt.allocPrint(arena, "/story/{s}", .{stories[0].id}) };
            page.content = if (now.problem) |p| .{ .problem = p } else .empty;
            return managerPage(arena, 200, page);
        }
        if (std.mem.eql(u8, path, "/search")) {
            page.content = .search;
            page.query = try view_of.parameter(arena, query, "q") orelse "";
            page.at = try view_of.parameter(arena, query, "at");
            return managerPage(arena, 200, page);
        }
        if (std.mem.cutPrefix(u8, path, "/story/")) |id| {
            // These pages wait for the story, so a link keeps working once the build does.
            if (find(stories, id)) |s| {
                page.view = try view.changes(arena, s, globals);
                page.content = .{ .story = s };
                page.at = s.id;
                // A form without a script sends every argument. The address keeps only the changed ones.
                const link = try std.fmt.allocPrint(arena, "/story/{s}{f}", .{ s.id, page.view });
                const same = std.mem.eql(u8, query, std.mem.trimStart(u8, link["/story/".len + s.id.len ..], "?"));
                if (!same and link.len <= max_location) return .{ .status = 302, .location = link };
            } else if (now.build == null) page.content = .{ .problem = now.problem orelse "" };
            return managerPage(arena, if (page.content == .missing) 404 else 200, page);
        }
        if (std.mem.cutPrefix(u8, path, "/preview/")) |id| return preview(arena, now, view, revision, id);
        return plain(404, "Not found\n");
    }

    fn preview(arena: std.mem.Allocator, now: Workshop.View, view: View, revision: []const u8, id: []const u8) error{OutOfMemory}!Reply {
        var page: Preview = .{ .revision = revision };
        const stale: ?Notice = if (now.problem) |p| .{ .heading = "The stories did not build", .detail = p } else null;
        const build = now.build orelse {
            page.notices = if (stale) |n| &.{n} else &.{};
            return page.reply(arena, 500);
        };
        const s = find(build.stories, id) orelse {
            page.notices = &.{stale orelse .{ .heading = "There is no story with this link" }};
            return page.reply(arena, 404);
        };
        page.head = build.head;
        page.title = try std.fmt.allocPrint(arena, "{s} / {s}", .{ s.title, s.name });
        var failed: Notice = .{ .heading = "This story did not render" };
        switch (try build.renderer.ask(arena, .{ .render = .{ .id = id, .args = view.args, .globals = view.globals } })) {
            .answer => |answer| switch (answer) {
                .rendered => |rendered| {
                    page.html = rendered.html;
                    page.over_story = true;
                    page.tools = view.tools;
                    page.canvas = s.canvas;
                    var notices: std.ArrayList(Notice) = .empty;
                    if (stale) |n| try notices.append(arena, .{ .heading = n.heading, .text = "This is the last version that did.", .detail = n.detail });
                    if (rendered.refused.len > 0) try notices.append(arena, try refusals(arena, rendered.refused));
                    page.notices = notices.items;
                    return page.reply(arena, 200);
                },
                .failure => |f| failed.text = f.message,
                else => failed.text = Renderer.explain(error.BadAnswer),
            },
            .problem => |p| {
                failed.text = Renderer.explain(p.cause);
                failed.detail = try project.sourcePaths(arena, p.output);
            },
        }
        page.notices = &.{failed};
        return page.reply(arena, 500);
    }
};

/// Longer addresses do not fit into bolt's response head.
const max_location = 8 * 1024;

fn refusals(arena: std.mem.Allocator, refused: []const zbook.protocol.Refusal) error{OutOfMemory}!Notice {
    var lines: std.ArrayList(u8) = .empty;
    for (refused) |r| try lines.print(arena, "{s}: {s}\n", .{ r.name, r.reason });
    return .{ .heading = "Some arguments in the address were not used", .text = "The story's own values are shown instead.", .detail = lines.items };
}

fn find(stories: []const StoryInfo, id: []const u8) ?StoryInfo {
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
    title: []const u8 = "zbook",
    revision: []const u8,
    head: []const u8 = "",
    tools: []const zbook.protocol.Setting = &.{},
    canvas: []const zbook.protocol.Setting = &.{},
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
        try out.writeAll("<!doctype html>");
        try h.open("html", .{ .lang = "en" });
        try h.open("head", .{});
        try h.open("meta", .{ .charset = "utf-8" });
        try h.open("meta", .{ .name = "viewport", .content = "width=device-width, initial-scale=1" });
        try h.element("title", .{}, p.title);
        try manager.liveScript(&h, p.revision);
        try h.markup(zbook.raw(p.head));
        try canvas.write(&h, p.tools, p.canvas);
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
        try h.open("link", .{ .rel = "stylesheet", .href = "/_zbook/notice.css" });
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

fn isLocal(host: []const u8) bool {
    const name = if (std.mem.lastIndexOfScalar(u8, host, ':')) |colon| host[0..colon] else host;
    return std.ascii.eqlIgnoreCase(name, "localhost") or std.mem.eql(u8, name, "127.0.0.1");
}

/// Bolt may still be sending a body after the handler returned, and does not say when it is done.
/// Replies are therefore kept for longer than a local browser needs to read them.
const Bodies = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    kept: std.ArrayList(struct { state: std.heap.ArenaAllocator.State, expires_s: i64 }) = .empty,

    const lifetime_s = 120;

    fn keep(b: *Bodies, arena: std.heap.ArenaAllocator) void {
        const now = std.Io.Clock.awake.now(b.io).toSeconds();
        b.mutex.lockUncancelable(b.io);
        defer b.mutex.unlock(b.io);
        var expired: usize = 0;
        while (expired < b.kept.items.len and b.kept.items[expired].expires_s <= now) : (expired += 1)
            b.kept.items[expired].state.promote(b.gpa).deinit();
        b.kept.replaceRangeAssumeCapacity(0, expired, &.{});
        // Without memory to remember it, leaking the reply is the safe choice.
        b.kept.append(b.gpa, .{ .state = arena.state, .expires_s = now + lifetime_s }) catch {};
    }
};

/// Bolt calls a plain function, so what it needs is kept here. Set once, before the server starts.
var current: struct { site: Site, bodies: Bodies } = undefined;

/// Serves until the process ends. Returns an error when the port cannot be used.
pub fn run(gpa: std.mem.Allocator, io: std.Io, site: Site, port: u16) !void {
    current = .{ .site = site, .bodies = .{ .gpa = gpa, .io = io } };
    if (isTaken(io, port)) return error.AddressInUse;
    var server = bolt.Server.init("127.0.0.1", port, &handle, .{ .workers = 4 });
    try server.listen();
    std.debug.print("zbook is at http://localhost:{d}. Press Ctrl+C to stop.\n", .{port});
    try server.run();
}

/// Bolt shares its port with any other program that allows it, such as a second zbook, and the two would
/// then split the requests. Asking first avoids that.
pub fn isTaken(io: std.Io, port: u16) bool {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    stream.close(io);
    return true;
}

fn handle(req: *const bolt.Request, resp: *bolt.Response) void {
    var arena: std.heap.ArenaAllocator = .init(current.bodies.gpa);
    const reply: Reply = if (req.version == .http_2)
        // Bolt cannot send large bodies over cleartext HTTP/2. Browsers never use it.
        plain(421, "zbook serves HTTP/1.1\n")
    else
        current.site.respond(arena.allocator(), req.method, req.path(), req.query() orelse "", req.header("host")) catch plain(500, "Out of memory\n");
    resp.status = reply.status;
    resp.body = reply.body;
    for ([_]?bolt.Header{
        .{ .name = "content-type", .value = reply.content_type },
        .{ .name = "content-security-policy", .value = reply.policy },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        .{ .name = "referrer-policy", .value = "no-referrer" },
        if (reply.location) |to| .{ .name = "location", .value = to } else null,
    }) |header| if (header) |h| resp.setHeader(h.name, h.value) catch {};
    current.bodies.keep(arena);
}

const testing = std.testing;

test "a port that something listens on is taken" {
    const io = testing.io;
    const any: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try any.listen(io, .{});
    const port = listener.socket.address.getPort();
    try testing.expect(isTaken(io, port));
    listener.deinit(io);
    try testing.expect(!isTaken(io, port));
}

test "routes" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var workshop: Workshop = .{ .gpa = testing.allocator, .io = testing.io, .store = try tmp.dir.realPathFileAlloc(testing.io, ".", arena) };
    defer workshop.deinit();
    try workshop.load(@import("test_options").renderer_fixture);
    const site: Site = .{ .workshop = &workshop };
    const local = "localhost:6006";

    const home = try site.respond(arena, .GET, "/", "", local);
    try testing.expectEqual(302, home.status);
    try testing.expectEqualStrings("/story/misbehaving--fine", home.location.?);

    const home_page = try site.respond(arena, .GET, home.location.?, "", local);
    const fine = try site.respond(arena, .GET, "/preview/misbehaving--fine", "", "127.0.0.1:6006");
    try testing.expectEqual(200, fine.status);
    try testing.expect(std.mem.indexOf(u8, fine.body, "<body><p>fine</p></body>") != null);

    const crash = try site.respond(arena, .GET, "/preview/misbehaving--exits", "", local);
    try testing.expectEqual(500, crash.status);
    try testing.expect(std.mem.indexOf(u8, crash.body, "did not render") != null);
    try testing.expect(std.mem.indexOf(u8, crash.body, "<Exits>") == null);

    // Only what differs from the story stays in the address, and that address is final.
    const shown = "misbehaving--echo";
    const redirect = try site.respond(arena, .GET, "/story/" ++ shown, "arg.word=a%26b&arg.count=1&null.note=1", local);
    try testing.expectEqualStrings("/story/" ++ shown ++ "?arg.word=a%26b", redirect.location.?);
    const page = try site.respond(arena, .GET, "/story/" ++ shown, "arg.word=a%26b", local);
    try testing.expectEqual(200, page.status);
    try testing.expect(std.mem.indexOf(u8, page.body, "src=\"/preview/" ++ shown ++ "?arg.word=a%26b\"") != null);
    const echoed = try site.respond(arena, .GET, "/preview/" ++ shown, "arg.word=a%26b&arg.count=many", local);
    try testing.expectEqual(200, echoed.status);
    try testing.expect(std.mem.indexOf(u8, echoed.body, "<p>a&amp;b 1</p>") != null);
    try testing.expect(std.mem.indexOf(u8, echoed.body, "count: expected a whole number from 0 to 255") != null);
    const long = try site.respond(arena, .GET, "/story/" ++ shown, "arg.count=1&arg.word=" ++ "a" ** max_location, local);
    try testing.expectEqual(200, long.status);

    // A global stays on the way to other stories, and the arguments do not.
    const dark = try site.respond(arena, .GET, "/story/" ++ shown, "arg.word=y&global.theme=dark", local);
    try testing.expect(std.mem.indexOf(u8, dark.body, "href=\"/story/misbehaving--fine?global.theme=dark\"") != null);
    const darker = try site.respond(arena, .GET, "/preview/misbehaving--fine", "global.theme=dark", local);
    try testing.expect(std.mem.indexOf(u8, darker.body, "<i>dark</i><p>fine</p>") != null);

    // The project's head and assets reach previews, and zbook's own style does not.
    try testing.expect(std.mem.indexOf(u8, fine.body, "<link rel=\"stylesheet\" href=\"/assets/renderer.zig\">") != null);
    try testing.expect(std.mem.indexOf(u8, fine.body, "manager.css") == null);
    try testing.expect(std.mem.indexOf(u8, home_page.body, "/assets/") == null);
    try testing.expectEqual(200, (try site.respond(arena, .GET, "/assets/renderer.zig", "", local)).status);
    try testing.expectEqual(404, (try site.respond(arena, .GET, "/assets/../build.zig", "", local)).status);

    const phone = try site.respond(arena, .GET, "/story/" ++ shown, "view.size=390x844&view.zoom=50", local);
    try testing.expect(std.mem.indexOf(u8, phone.body, " width=\"390\" height=\"844\"") != null);
    try testing.expect(std.mem.indexOf(u8, phone.body, "href=\"/story/misbehaving--fine?view.size=390x844&amp;view.zoom=50\"") != null);

    const found = try site.respond(arena, .GET, "/search", "q=ech&at=misbehaving--echo&global.theme=dark", local);
    try testing.expect(std.mem.indexOf(u8, found.body, "<a href=\"/story/misbehaving--echo?global.theme=dark\" aria-current=\"page\">") != null);
    try testing.expect(std.mem.indexOf(u8, found.body, "misbehaving--fine") == null);
    try testing.expect(std.mem.indexOf(u8, found.body, "1 story matches") != null);

    const panic = try site.respond(arena, .GET, "/preview/misbehaving--panics", "", local);
    try testing.expect(std.mem.indexOf(u8, panic.body, "the story panicked") != null);

    for ([_][]const u8{ "/nope", "/story/", "/story/nope", "/preview/nope", "/preview/../x", "/_zbook/server.zig" }) |path|
        try testing.expectEqual(404, (try site.respond(arena, .GET, path, "", local)).status);
    try testing.expectEqual(405, (try site.respond(arena, .POST, "/", "", local)).status);
    for ([_]?[]const u8{ null, "evil.example", "evil.example:6006", "localhost.evil.example" }) |host|
        try testing.expectEqual(403, (try site.respond(arena, .GET, "/", "", host)).status);
}

test "a failed build covers the last good one, and pages can tell that something changed" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var workshop: Workshop = .{ .gpa = testing.allocator, .io = testing.io, .store = try tmp.dir.realPathFileAlloc(testing.io, ".", arena) };
    defer workshop.deinit();
    const site: Site = .{ .workshop = &workshop };
    const host = "localhost";
    const story = "misbehaving--fine";

    // Nothing has ever built: every page says why, and none claims that the story does not exist.
    try workshop.fail("a.zig:1:1: error: <no>");
    for ([_][]const u8{ "/", "/story/" ++ story, "/preview/" ++ story }) |path| {
        const reply = try site.respond(arena, .GET, path, "", host);
        try testing.expect(reply.status != 404);
        try testing.expect(std.mem.indexOf(u8, reply.body, "a.zig:1:1: error: &lt;no&gt;") != null);
        try testing.expect(std.mem.indexOf(u8, reply.body, "/_zbook/live.js") != null);
    }

    const before = try site.respond(arena, .GET, "/_zbook/revision", "", host);
    try workshop.load(@import("test_options").renderer_fixture);
    const after = try site.respond(arena, .GET, "/_zbook/revision", "", host);
    try testing.expect(!std.mem.eql(u8, before.body, after.body));

    try workshop.fail("b.zig:1:1: error: later");
    const covered = try site.respond(arena, .GET, "/preview/" ++ story, "", host);
    try testing.expectEqual(200, covered.status);
    try testing.expect(std.mem.indexOf(u8, covered.body, "<p>fine</p>") != null);
    try testing.expect(std.mem.indexOf(u8, covered.body, "b.zig:1:1") != null);
}
