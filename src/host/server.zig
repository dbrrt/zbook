//! Answers the browser. `respond` holds the routes and knows nothing about sockets; `run` connects it
//! to bolt.
const std = @import("std");
const bolt = @import("bolt");
const zbook = @import("zbook");
const manager = @import("manager.zig");
const Renderer = @import("Renderer.zig");
const StoryInfo = zbook.protocol.StoryInfo;

pub const Reply = struct {
    status: u16 = 200,
    content_type: []const u8 = "text/html; charset=utf-8",
    body: []const u8 = "",
    policy: []const u8 = manager_policy,
    location: ?[]const u8 = null,
};

const manager_policy = "default-src 'none'; style-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
/// A story may run its own scripts, but only zbook may frame it.
const preview_policy = "frame-ancestors 'self'";

pub const Site = struct {
    renderer: *Renderer,
    /// In the order of `manager.lessThan`.
    stories: []const StoryInfo,

    /// The reply lives in `arena`. `host` is the request's Host header.
    pub fn respond(site: Site, arena: std.mem.Allocator, method: bolt.Method, path: []const u8, host: ?[]const u8) error{OutOfMemory}!Reply {
        // Stops other websites from reaching this server through a DNS name they control.
        if (!isLocal(host orelse "")) return plain(403, "zbook answers only to localhost\n");
        if (method != .GET and method != .HEAD) return plain(405, "Method not allowed\n");
        if (std.mem.eql(u8, path, "/_zbook/manager.css"))
            return .{ .content_type = "text/css; charset=utf-8", .body = @embedFile("manager.css") };
        if (std.mem.eql(u8, path, "/")) {
            if (site.stories.len == 0) return site.managerPage(arena, null);
            return .{ .status = 302, .location = try std.fmt.allocPrint(arena, "/story/{s}", .{site.stories[0].id}) };
        }
        if (std.mem.cutPrefix(u8, path, "/story/")) |id| if (site.find(id)) |s| return site.managerPage(arena, s);
        if (std.mem.cutPrefix(u8, path, "/preview/")) |id| if (site.find(id)) |s| return site.preview(arena, s);
        return plain(404, "Not found\n");
    }

    fn find(site: Site, id: []const u8) ?StoryInfo {
        for (site.stories) |s| if (std.mem.eql(u8, s.id, id)) return s;
        return null;
    }

    fn managerPage(site: Site, arena: std.mem.Allocator, selected: ?StoryInfo) error{OutOfMemory}!Reply {
        var out: std.Io.Writer.Allocating = .init(arena);
        manager.page(&out.writer, site.stories, selected) catch return plain(500, "The page could not be written; a title may be nested too deeply\n");
        return .{ .body = out.written() };
    }

    fn preview(site: Site, arena: std.mem.Allocator, s: StoryInfo) error{OutOfMemory}!Reply {
        const problem = if (site.renderer.ask(arena, .{ .render = .{ .id = s.id } })) |answer| switch (answer) {
            .html => |html| return previewPage(arena, 200, s, html, null),
            .failure => |f| f.message,
            else => Renderer.explain(error.BadAnswer),
        } else |e| if (e == error.OutOfMemory) return error.OutOfMemory else Renderer.explain(e);
        return previewPage(arena, 500, s, "", problem);
    }
};

fn previewPage(arena: std.mem.Allocator, status: u16, s: StoryInfo, story_html: []const u8, problem: ?[]const u8) error{OutOfMemory}!Reply {
    var out: std.Io.Writer.Allocating = .init(arena);
    writePreview(&out.writer, s, story_html, problem) catch return error.OutOfMemory;
    return .{ .status = status, .body = out.written(), .policy = preview_policy };
}

fn writePreview(out: *std.Io.Writer, s: StoryInfo, story_html: []const u8, problem: ?[]const u8) zbook.Html.Error!void {
    var h: zbook.Html = .init(out);
    try out.writeAll("<!doctype html>");
    try h.open("html", .{ .lang = "en" });
    try h.open("head", .{});
    try h.open("meta", .{ .charset = "utf-8" });
    try h.open("meta", .{ .name = "viewport", .content = "width=device-width, initial-scale=1" });
    try h.open("title", .{});
    try h.print("{s} / {s}", .{ s.title, s.name });
    try h.close("title");
    try h.close("head");
    try h.open("body", .{});
    if (problem) |message| {
        try h.open("div", .{ .role = "alert" });
        try h.element("h1", .{}, "This story did not render");
        try h.element("p", .{}, message);
        try h.close("div");
    } else try h.markup(zbook.raw(story_html));
    try h.close("body");
    try h.close("html");
}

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
    std.debug.print("zbook is at http://localhost:{d} with {d} {s}. Press Ctrl+C to stop.\n", .{
        port, site.stories.len, if (site.stories.len == 1) "story" else "stories",
    });
    try server.run();
}

/// Bolt shares its port with any other program that allows it, such as a second zbook, and the two would
/// then split the requests. Asking first avoids that.
fn isTaken(io: std.Io, port: u16) bool {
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
        current.site.respond(arena.allocator(), req.method, req.path(), req.header("host")) catch plain(500, "Out of memory\n");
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
    var renderer: Renderer = .{ .io = testing.io, .argv = &.{@import("test_options").renderer_fixture} };
    defer renderer.deinit();
    const site: Site = .{ .renderer = &renderer, .stories = &.{
        .{ .id = "misbehaving--fine", .title = "Misbehaving", .name = "Fine" },
        .{ .id = "misbehaving--exits", .title = "Misbehaving", .name = "<Exits>" },
    } };
    const local = "localhost:6006";

    const home = try site.respond(arena, .GET, "/", local);
    try testing.expectEqual(302, home.status);
    try testing.expectEqualStrings("/story/misbehaving--fine", home.location.?);

    const fine = try site.respond(arena, .GET, "/preview/misbehaving--fine", "127.0.0.1:6006");
    try testing.expectEqual(200, fine.status);
    try testing.expect(std.mem.indexOf(u8, fine.body, "<body><p>fine</p></body>") != null);

    const crash = try site.respond(arena, .GET, "/preview/misbehaving--exits", local);
    try testing.expectEqual(500, crash.status);
    try testing.expect(std.mem.indexOf(u8, crash.body, "did not render") != null);
    try testing.expect(std.mem.indexOf(u8, crash.body, "<Exits>") == null);

    for ([_][]const u8{ "/nope", "/story/", "/story/nope", "/preview/nope", "/preview/../x", "/_zbook/server.zig" }) |path|
        try testing.expectEqual(404, (try site.respond(arena, .GET, path, local)).status);
    try testing.expectEqual(405, (try site.respond(arena, .POST, "/", local)).status);
    for ([_]?[]const u8{ null, "evil.example", "evil.example:6006", "localhost.evil.example" }) |host|
        try testing.expectEqual(403, (try site.respond(arena, .GET, "/", host)).status);
}
