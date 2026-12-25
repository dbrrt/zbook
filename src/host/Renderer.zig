//! Runs a renderer as a child process and asks it for stories. A renderer that crashes, hangs, or
//! talks nonsense is stopped, and a fresh one is started for the next request.
const std = @import("std");
const protocol = @import("zbook").protocol;
const Renderer = @This();

io: std.Io,
argv: []const []const u8,
/// How long one answer may take.
timeout_ms: i64 = 5_000,
/// Requests take turns: the protocol answers in order.
mutex: std.Io.Mutex = .init,
child: ?std.process.Child = null,

pub const Error = error{ OutOfMemory, CannotStart, Stopped, TimedOut, BadAnswer, VersionMismatch };

/// The answer lives in `arena`.
pub fn ask(r: *Renderer, arena: std.mem.Allocator, request: protocol.Request) Error!protocol.Response {
    r.mutex.lockUncancelable(r.io);
    defer r.mutex.unlock(r.io);
    if (r.child != null and !r.isQuiet()) r.stop();
    if (r.child == null) try r.start(arena);
    return r.exchange(arena, request);
}

pub fn deinit(r: *Renderer) void {
    r.stop();
}

/// What to tell the person looking at the page.
pub fn explain(e: Error) []const u8 {
    return switch (e) {
        error.OutOfMemory => "zbook ran out of memory.",
        error.CannotStart => "The program that renders the stories could not be started.",
        error.Stopped => "The program that renders the stories stopped, probably because the story crashed. The terminal running zbook shows why.",
        error.TimedOut => "The story took too long to render and was stopped.",
        error.BadAnswer => "The program that renders the stories sent an answer zbook does not understand. A story must not write to standard output.",
        error.VersionMismatch => "The stories were built with a different version of zbook. Use the same version for both.",
    };
}

fn start(r: *Renderer, arena: std.mem.Allocator) Error!void {
    r.child = std.process.spawn(r.io, .{ .argv = r.argv, .stdin = .pipe, .stdout = .pipe }) catch return error.CannotStart;
    const reply = try r.exchange(arena, .{ .hello = .{ .version = protocol.version } });
    if (reply == .hello and reply.hello.version == protocol.version) return;
    r.stop();
    return if (reply == .hello or (reply == .failure and reply.failure.code == .version_mismatch)) error.VersionMismatch else error.BadAnswer;
}

/// Between requests a healthy renderer is running and has nothing to say.
fn isQuiet(r: *Renderer) bool {
    var fds = [_]std.posix.pollfd{.{ .fd = r.child.?.stdout.?.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    return (std.posix.poll(&fds, 0) catch return false) == 0;
}

fn stop(r: *Renderer) void {
    if (r.child) |*child| child.kill(r.io);
    r.child = null;
}

fn exchange(r: *Renderer, arena: std.mem.Allocator, request: protocol.Request) Error!protocol.Response {
    errdefer r.stop();
    const frame = protocol.encode(arena, request) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.BadAnswer;
    r.child.?.stdin.?.writeStreamingAll(r.io, frame) catch return error.Stopped;

    const deadline = r.now() + r.timeout_ms;
    var header: [4]u8 = undefined;
    try r.readAll(&header, deadline);
    const payload = try arena.alloc(u8, protocol.frameLength(&header) catch return error.BadAnswer);
    try r.readAll(payload, deadline);
    return protocol.decode(protocol.Response, arena, payload) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.MalformedFrame => error.BadAnswer,
    };
}

fn readAll(r: *Renderer, buffer: []u8, deadline: i64) Error!void {
    const fd = r.child.?.stdout.?.handle;
    var filled: usize = 0;
    while (filled < buffer.len) {
        const left = deadline - r.now();
        if (left <= 0) return error.TimedOut;
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        if ((std.posix.poll(&fds, @intCast(left)) catch return error.Stopped) == 0) return error.TimedOut;
        const n = std.posix.read(fd, buffer[filled..]) catch return error.Stopped;
        if (n == 0) return error.Stopped;
        filled += n;
    }
}

fn now(r: *Renderer) i64 {
    return std.Io.Clock.awake.now(r.io).toMilliseconds();
}

const testing = std.testing;
const fixture = @import("test_options").renderer_fixture;

fn render(r: *Renderer, arena: std.mem.Allocator, id: []const u8) Error!protocol.Response {
    return r.ask(arena, .{ .render = .{ .id = id } });
}

test "a renderer that crashes, hangs, or writes to standard output is replaced" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var r: Renderer = .{ .io = testing.io, .argv = &.{fixture} };
    defer r.deinit();

    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, arena, "misbehaving--fine")).html);
    try testing.expectError(error.Stopped, render(&r, arena, "misbehaving--exits"));
    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, arena, "misbehaving--fine")).html);
    try testing.expectError(error.BadAnswer, render(&r, arena, "misbehaving--prints"));
    r.timeout_ms = 300;
    try testing.expectError(error.TimedOut, render(&r, arena, "misbehaving--hangs"));
    r.timeout_ms = 5_000;
    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, arena, "misbehaving--fine")).html);
}

test "a renderer that died while idle is replaced before the next request" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var r: Renderer = .{ .io = testing.io, .argv = &.{fixture} };
    defer r.deinit();
    _ = try render(&r, state.allocator(), "misbehaving--fine");
    try std.posix.kill(r.child.?.id.?, .KILL);
    // The pipe closes once the process is gone.
    while (r.isQuiet()) try std.Io.sleep(testing.io, .fromMilliseconds(1), .awake);
    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, state.allocator(), "misbehaving--fine")).html);
}

test "a program that is missing or is not a renderer is reported" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var missing: Renderer = .{ .io = testing.io, .argv = &.{"/nonexistent/renderer"} };
    defer missing.deinit();
    try testing.expectError(error.CannotStart, missing.ask(state.allocator(), .{ .list = .{} }));
    var echo: Renderer = .{ .io = testing.io, .argv = &.{"cat"} };
    defer echo.deinit();
    // It repeats the greeting, which looks right, and then the question, which does not.
    try testing.expectError(error.BadAnswer, echo.ask(state.allocator(), .{ .list = .{} }));
}
