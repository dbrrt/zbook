//! Connects the site to bolt, and answers what needs the machine: assets, and who may ask at all.
const std = @import("std");
const bolt = @import("bolt");
const zbook = @import("zbook");
const site = @import("site");
const assets = @import("assets.zig");
const Renderer = @import("Renderer.zig");
const Workshop = @import("Workshop.zig");
const project = @import("project.zig");
const Reply = site.Reply;

/// Applies to an asset that is opened by itself, such as an SVG image with a script inside.
const asset_policy = "default-src 'none'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; font-src 'self'; media-src 'self'; sandbox; frame-ancestors 'self'";

pub const Site = struct {
    workshop: *Workshop,
    /// Tells this run of zbook from earlier ones, so that pages left open notice a restart.
    session: u32 = 0,

    /// The reply lives in `arena`. `host` is the request's Host header.
    pub fn respond(s: Site, arena: std.mem.Allocator, method: bolt.Method, path: []const u8, query: []const u8, host: ?[]const u8) error{OutOfMemory}!Reply {
        // Stops other websites from reaching this server through a DNS name they control.
        if (!isLocal(host orelse "")) return plain(403, "zbook answers only to localhost\n");
        if (method != .GET and method != .HEAD) return plain(405, "Method not allowed\n");

        const now = try s.workshop.view(arena);
        defer s.workshop.release(now);
        inline for (.{ .{ "/assets/", "assets" }, .{ "/_client/", "bundles" } }) |place| if (std.mem.cutPrefix(u8, path, place[0])) |name| if (now.build) |b| if (@field(b.index, place[1])) |directory| {
            if (comptime std.mem.eql(u8, place[0], "/_client/")) if (try refreshHot(arena, s.workshop.io, directory, name)) |reply| return reply;
            const file = try assets.read(arena, s.workshop.io, directory, name) orelse return plain(404, "Not found\n");
            return .{ .content_type = file.content_type, .body = file.body, .policy = asset_policy };
        };
        var none: u8 = 0;
        const reply = try site.respond(arena, .{
            .book = if (now.build) |b| b.index else null,
            .problem = now.problem,
            .revision = try std.fmt.allocPrint(arena, "{x}-{d}", .{ s.session, now.revision }),
            .renderer = if (now.build) |b| rendererOf(&b.renderer) else .{ .context = &none, .render = cannotRender },
        }, path, query);
        if (reply.status == 404) if (now.build) |b| if (b.index.public) |directory| {
            // An address in a story can be relative. Storybook's previews are at the root, and people write for that.
            const name = std.mem.cutPrefix(u8, path, "/preview/") orelse std.mem.cutPrefix(u8, path, "/") orelse return reply;
            const file = try assets.read(arena, s.workshop.io, directory, name) orelse return reply;
            // A service worker makes requests of its own, and scripts of the project may do that in a preview, too.
            const is_script = std.mem.startsWith(u8, file.content_type, "text/javascript");
            return .{ .content_type = file.content_type, .body = file.body, .policy = if (is_script) "" else asset_policy };
        };
        return reply;
    }
};

fn cannotRender(_: *anyopaque, _: std.mem.Allocator, _: @FieldType(zbook.protocol.Request, "render")) error{OutOfMemory}!site.Rendered {
    return .{ .problem = .{ .text = "Nothing has been built yet." } };
}

/// Lets the site render through a process.
pub fn rendererOf(renderer: *Renderer) site.Renderer {
    return .{ .context = renderer, .render = &struct {
        fn render(context: *anyopaque, arena: std.mem.Allocator, request: @FieldType(zbook.protocol.Request, "render")) error{OutOfMemory}!site.Rendered {
            const r: *Renderer = @ptrCast(@alignCast(context));
            return switch (try r.ask(arena, .{ .render = request })) {
                .answer => |answer| switch (answer) {
                    .rendered => |rendered| .{ .rendered = rendered },
                    .failure => |f| .{ .problem = .{ .text = f.message } },
                    else => .{ .problem = .{ .text = Renderer.explain(error.BadAnswer) } },
                },
                .problem => |p| .{ .problem = .{ .text = Renderer.explain(p.cause), .detail = try project.sourcePaths(arena, p.output) } },
            };
        }
    }.render };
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
pub fn run(gpa: std.mem.Allocator, io: std.Io, answers: Site, port: u16) !void {
    current = .{ .site = answers, .bodies = .{ .gpa = gpa, .io = io } };
    if (isTaken(io, port)) return error.AddressInUse;
    var server = bolt.Server.init("127.0.0.1", port, &handle, .{ .workers = 4 });
    try server.listen();
    std.debug.print("zbook is at http://localhost:{d}. Press Ctrl+C to stop.\n", .{port});
    try server.run();
}

/// Serves on a free port, which it returns, for as long as the process runs.
pub fn start(gpa: std.mem.Allocator, io: std.Io, answers: Site) !u16 {
    const kept = struct {
        var server: bolt.Server = undefined;

        fn serve() void {
            server.run() catch {};
        }
    };
    current = .{ .site = answers, .bodies = .{ .gpa = gpa, .io = io } };
    kept.server = bolt.Server.init("127.0.0.1", 0, &handle, .{ .workers = 2 });
    try kept.server.listen();
    (try std.Thread.spawn(.{}, kept.serve, .{})).detach();
    return std.mem.bigToNative(u16, kept.server.bound_addr.port);
}

/// Bolt shares its port with any other program that allows it, such as a second zbook, and the two would
/// then split the requests. Asking first avoids that.
pub fn isTaken(io: std.Io, port: u16) bool {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    stream.close(io);
    return true;
}

/// Asks Bun to bundle the story's TSX as it is now. The file is then served from disk.
fn refreshHot(arena: std.mem.Allocator, io: std.Io, bundles: []const u8, name: []const u8) error{OutOfMemory}!?Reply {
    const build_dir = std.fs.path.dirname(bundles) orelse return null;
    const port_text = std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ build_dir, "hot.port" }), arena, .limited(16)) catch return null;
    const port = std.fmt.parseInt(u16, std.mem.trim(u8, port_text, " \n"), 10) catch return null;
    const decoded = std.Uri.percentDecodeInPlace(try arena.dupe(u8, name));
    if (decoded.len == 0 or decoded[0] == '.' or std.mem.indexOfAny(u8, decoded, "/\\") != null) return plain(404, "Not found\n");
    const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/{s}", .{ port, decoded });
    var client: std.http.Client = .{ .allocator = arena, .io = io };
    defer client.deinit();
    var sink: std.Io.Writer.Allocating = .init(arena);
    const fetched = client.fetch(.{ .location = .{ .url = url }, .response_writer = &sink.writer }) catch return plain(502, "Bun could not hotload the client\n");
    if (fetched.status != .ok) return .{ .status = @intFromEnum(fetched.status), .content_type = "text/plain; charset=utf-8", .body = sink.written(), .policy = asset_policy };
    return null;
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
    try workshop.load(.{ .file = @import("test_options").renderer_fixture });
    const answers: Site = .{ .workshop = &workshop };
    const local = "localhost:6006";

    const home = try answers.respond(arena, .GET, "/", "", local);
    try testing.expectEqual(302, home.status);
    try testing.expectEqualStrings("/story/misbehaving--fine", home.location.?);

    const home_page = try answers.respond(arena, .GET, home.location.?, "", local);
    const fine = try answers.respond(arena, .GET, "/preview/misbehaving--fine", "", "127.0.0.1:6006");
    try testing.expectEqual(200, fine.status);
    try testing.expect(std.mem.indexOf(u8, fine.body, "<body><p>fine</p></body>") != null);

    const crash = try answers.respond(arena, .GET, "/preview/misbehaving--exits", "", local);
    try testing.expectEqual(500, crash.status);
    try testing.expect(std.mem.indexOf(u8, crash.body, "did not render") != null);
    try testing.expect(std.mem.indexOf(u8, crash.body, "<Exits>") == null);

    // Only what differs from the story stays in the address, and that address is final.
    const shown = "misbehaving--echo";
    const redirect = try answers.respond(arena, .GET, "/story/" ++ shown, "arg.word=a%26b&arg.count=1&null.note=1", local);
    try testing.expectEqualStrings("/story/" ++ shown ++ "?arg.word=a%26b", redirect.location.?);
    const page = try answers.respond(arena, .GET, "/story/" ++ shown, "arg.word=a%26b", local);
    try testing.expectEqual(200, page.status);
    try testing.expect(std.mem.indexOf(u8, page.body, "src=\"/preview/" ++ shown ++ "?arg.word=a%26b\"") != null);
    const echoed = try answers.respond(arena, .GET, "/preview/" ++ shown, "arg.word=a%26b&arg.count=many", local);
    try testing.expectEqual(200, echoed.status);
    try testing.expect(std.mem.indexOf(u8, echoed.body, "<p>a&amp;b 1</p>") != null);
    try testing.expect(std.mem.indexOf(u8, echoed.body, "count: expected a whole number from 0 to 255") != null);
    const long = try answers.respond(arena, .GET, "/story/" ++ shown, "arg.count=1&arg.word=" ++ "a" ** (8 * 1024), local);
    try testing.expectEqual(200, long.status);

    // A global stays on the way to other stories, and the arguments do not.
    const dark = try answers.respond(arena, .GET, "/story/" ++ shown, "arg.word=y&global.theme=dark", local);
    try testing.expect(std.mem.indexOf(u8, dark.body, "href=\"/story/misbehaving--fine?global.theme=dark\"") != null);
    const darker = try answers.respond(arena, .GET, "/preview/misbehaving--fine", "global.theme=dark", local);
    try testing.expect(std.mem.indexOf(u8, darker.body, "<i>dark</i><p>fine</p>") != null);

    // The project's head and assets reach previews, and zbook's own style does not.
    try testing.expect(std.mem.indexOf(u8, fine.body, "<link rel=\"stylesheet\" href=\"/assets/renderer.zig\">") != null);
    try testing.expect(std.mem.indexOf(u8, fine.body, "manager.css") == null);
    try testing.expect(std.mem.indexOf(u8, home_page.body, "/assets/") == null);
    try testing.expectEqual(200, (try answers.respond(arena, .GET, "/assets/renderer.zig", "", local)).status);
    try testing.expectEqual(404, (try answers.respond(arena, .GET, "/assets/../build.zig", "", local)).status);

    const phone = try answers.respond(arena, .GET, "/story/" ++ shown, "view.size=390x844&view.zoom=50", local);
    try testing.expect(std.mem.indexOf(u8, phone.body, " width=\"390\" height=\"844\"") != null);
    try testing.expect(std.mem.indexOf(u8, phone.body, "href=\"/story/misbehaving--fine?view.size=390x844&amp;view.zoom=50\"") != null);

    const found = try answers.respond(arena, .GET, "/search", "q=ech&at=misbehaving--echo&global.theme=dark", local);
    try testing.expect(std.mem.indexOf(u8, found.body, "<a href=\"/story/misbehaving--echo?global.theme=dark\" aria-current=\"page\">") != null);
    try testing.expect(std.mem.indexOf(u8, found.body, "<li><a href=\"/story/misbehaving--fine") == null);
    try testing.expect(std.mem.indexOf(u8, found.body, "1 story matches") != null);

    const panic = try answers.respond(arena, .GET, "/preview/misbehaving--panics", "", local);
    try testing.expect(std.mem.indexOf(u8, panic.body, "the story panicked") != null);

    for ([_][]const u8{ "/nope", "/story/", "/story/nope", "/preview/nope", "/preview/../x", "/_zbook/server.zig" }) |path|
        try testing.expectEqual(404, (try answers.respond(arena, .GET, path, "", local)).status);
    try testing.expectEqual(405, (try answers.respond(arena, .POST, "/", "", local)).status);
    for ([_]?[]const u8{ null, "evil.example", "evil.example:6006", "localhost.evil.example" }) |host|
        try testing.expectEqual(403, (try answers.respond(arena, .GET, "/", "", host)).status);
}

test "a failed build covers the last good one, and pages can tell that something changed" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var workshop: Workshop = .{ .gpa = testing.allocator, .io = testing.io, .store = try tmp.dir.realPathFileAlloc(testing.io, ".", arena) };
    defer workshop.deinit();
    const answers: Site = .{ .workshop = &workshop };
    const host = "localhost";
    const story = "misbehaving--fine";

    // Nothing has ever built: every page says why, and none claims that the story does not exist.
    try workshop.fail("a.zig:1:1: error: <no>");
    for ([_][]const u8{ "/", "/story/" ++ story, "/preview/" ++ story }) |path| {
        const reply = try answers.respond(arena, .GET, path, "", host);
        try testing.expect(reply.status != 404);
        try testing.expect(std.mem.indexOf(u8, reply.body, "a.zig:1:1: error: &lt;no&gt;") != null);
        try testing.expect(std.mem.indexOf(u8, reply.body, "/_zbook/live.js") != null);
    }

    const before = try answers.respond(arena, .GET, "/_zbook/revision", "", host);
    try workshop.load(.{ .file = @import("test_options").renderer_fixture });
    const after = try answers.respond(arena, .GET, "/_zbook/revision", "", host);
    try testing.expect(!std.mem.eql(u8, before.body, after.body));

    try workshop.fail("b.zig:1:1: error: later");
    const covered = try answers.respond(arena, .GET, "/preview/" ++ story, "", host);
    try testing.expectEqual(200, covered.status);
    try testing.expect(std.mem.indexOf(u8, covered.body, "<p>fine</p>") != null);
    try testing.expect(std.mem.indexOf(u8, covered.body, "b.zig:1:1") != null);
}
