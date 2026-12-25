//! Runs a renderer as a child process and asks it for stories. A renderer that crashes, hangs, or
//! talks nonsense is stopped, and a fresh one is started for the next request.
const std = @import("std");
const protocol = @import("zbook").protocol;
const Renderer = @This();

io: std.Io,
argv: []const []const u8,
/// How long one answer may take.
timeout_ms: i64 = 5_000,
/// Starting can mean loading a whole framework, on a busy machine.
start_ms: i64 = 30_000,
/// Requests take turns: the protocol answers in order.
mutex: std.Io.Mutex = .init,
child: ?std.process.Child = null,
/// The start of what the renderer wrote to standard error during the current request.
output: std.ArrayList(u8) = .empty,
/// Passes standard error on to zbook's own, too.
echo: bool = !@import("builtin").is_test,

pub const Error = error{ OutOfMemory, CannotStart, Stopped, TimedOut, BadAnswer, VersionMismatch };

pub const Outcome = union(enum) {
    answer: protocol.Response,
    problem: struct { cause: Error, output: []const u8 },
};

const max_output = 64 * 1024;
const trace_ms = 30_000;

/// The outcome lives in `arena`.
pub fn ask(r: *Renderer, arena: std.mem.Allocator, request: protocol.Request) error{OutOfMemory}!Outcome {
    r.mutex.lockUncancelable(r.io);
    defer r.mutex.unlock(r.io);
    r.output = .empty;
    const answer = r.attempt(arena, request) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => .{ .problem = .{ .cause = e, .output = r.output.items } },
    };
    return .{ .answer = answer };
}

fn attempt(r: *Renderer, arena: std.mem.Allocator, request: protocol.Request) Error!protocol.Response {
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
        error.Stopped => "The program that renders the stories stopped, probably because the story crashed.",
        error.TimedOut => "The story took too long to render and was stopped.",
        error.BadAnswer => "The program that renders the stories sent an answer zbook does not understand. A story must not write to standard output.",
        error.VersionMismatch => "The stories were built with a different version of zbook. Use the same version for both.",
    };
}

fn start(r: *Renderer, arena: std.mem.Allocator) Error!void {
    r.child = std.process.spawn(r.io, .{ .argv = r.argv, .stdin = .pipe, .stdout = .pipe, .stderr = .pipe }) catch return error.CannotStart;
    // This limit is for a story. Starting has its own.
    const story_ms = r.timeout_ms;
    r.timeout_ms = @max(r.start_ms, story_ms);
    defer r.timeout_ms = story_ms;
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
    errdefer {
        r.collect(arena);
        r.stop();
    }
    const frame = protocol.encode(arena, request) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.BadAnswer;
    r.child.?.stdin.?.writeStreamingAll(r.io, frame) catch return error.Stopped;

    const deadline = r.now() + r.timeout_ms;
    var header: [4]u8 = undefined;
    try r.readAll(arena, &header, deadline);
    const payload = try arena.alloc(u8, protocol.frameLength(&header) catch return error.BadAnswer);
    try r.readAll(arena, payload, deadline);
    return protocol.decode(protocol.Response, arena, payload) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.MalformedFrame => error.BadAnswer,
    };
}

/// Reads standard error on the side, so that a story that writes a lot there does not block.
fn readAll(r: *Renderer, arena: std.mem.Allocator, buffer: []u8, deadline: i64) Error!void {
    const child = r.child.?;
    var fds = [_]std.posix.pollfd{
        .{ .fd = child.stdout.?.handle, .events = std.posix.POLL.IN, .revents = 0 },
        .{ .fd = child.stderr.?.handle, .events = std.posix.POLL.IN, .revents = 0 },
    };
    var filled: usize = 0;
    while (filled < buffer.len) {
        // Writing the trace of a panic can take seconds on a busy machine. It is a crash, not a slow story.
        const panicked = std.mem.indexOf(u8, r.output.items, "panic: ") != null;
        const left = deadline + @as(i64, if (panicked) trace_ms else 0) - r.now();
        if (left <= 0) return if (panicked) error.Stopped else error.TimedOut;
        if ((std.posix.poll(&fds, @intCast(left)) catch return error.Stopped) == 0) continue;
        // A negative descriptor is one that poll skips.
        if (fds[1].revents != 0 and !r.readOutput(arena)) fds[1].fd = -1;
        if (fds[0].revents == 0) continue;
        const n = std.posix.read(fds[0].fd, buffer[filled..]) catch return error.Stopped;
        if (n == 0) return error.Stopped;
        filled += n;
    }
}

/// Reads the standard error that is there now. Returns false when there will be no more.
fn readOutput(r: *Renderer, arena: std.mem.Allocator) bool {
    var buffer: [4096]u8 = undefined;
    const n = std.posix.read(r.child.?.stderr.?.handle, &buffer) catch return false;
    if (n == 0) return false;
    if (r.echo) std.debug.print("{s}", .{buffer[0..n]});
    r.output.appendSlice(arena, buffer[0..@min(n, max_output - r.output.items.len)]) catch {};
    return true;
}

/// Reads what a renderer that is about to be stopped has already written.
fn collect(r: *Renderer, arena: std.mem.Allocator) void {
    var fds = [_]std.posix.pollfd{.{ .fd = r.child.?.stderr.?.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    const deadline = r.now() + 200;
    while (r.now() < deadline and (std.posix.poll(&fds, 0) catch 0) > 0) if (!r.readOutput(arena)) return;
}

fn now(r: *Renderer) i64 {
    return std.Io.Clock.awake.now(r.io).toMilliseconds();
}

const testing = std.testing;
const fixture = @import("test_options").renderer_fixture;

fn render(r: *Renderer, arena: std.mem.Allocator, id: []const u8) Error!protocol.Response {
    return unwrap(try r.ask(arena, .{ .render = .{ .id = id } }));
}

fn unwrap(outcome: Outcome) Error!protocol.Response {
    return switch (outcome) {
        .answer => |answer| answer,
        .problem => |problem| problem.cause,
    };
}

test "a renderer that crashes, hangs, or writes to standard output is replaced" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var r: Renderer = .{ .io = testing.io, .argv = &.{fixture} };
    defer r.deinit();

    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, arena, "misbehaving--fine")).rendered.html);
    try testing.expectError(error.Stopped, render(&r, arena, "misbehaving--exits"));
    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, arena, "misbehaving--fine")).rendered.html);
    try testing.expectError(error.BadAnswer, render(&r, arena, "misbehaving--prints"));
    r.timeout_ms = 300;
    try testing.expectError(error.TimedOut, render(&r, arena, "misbehaving--hangs"));
    r.timeout_ms = 5_000;
    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, arena, "misbehaving--fine")).rendered.html);
}

test "a crash keeps what the story wrote to standard error, however much" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var r: Renderer = .{ .io = testing.io, .argv = &.{fixture} };
    defer r.deinit();
    // Less than the trace needs.
    r.timeout_ms = 500;
    const crash = try r.ask(arena, .{ .render = .{ .id = "misbehaving--panics" } });
    try testing.expectEqual(error.Stopped, crash.problem.cause);
    try testing.expect(std.mem.indexOf(u8, crash.problem.output, "the story panicked") != null);
    r.timeout_ms = 5_000;
    try testing.expectEqualStrings("<p>loud</p>", (try render(&r, arena, "misbehaving--loud")).rendered.html);
    try testing.expectEqual(max_output, r.output.items.len);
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
    try testing.expectEqualStrings("<p>fine</p>", (try render(&r, state.allocator(), "misbehaving--fine")).rendered.html);
}

test "a program that is missing or is not a renderer is reported" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var missing: Renderer = .{ .io = testing.io, .argv = &.{"/nonexistent/renderer"} };
    defer missing.deinit();
    try testing.expectError(error.CannotStart, unwrap(try missing.ask(state.allocator(), .{ .list = .{} })));
    var echo: Renderer = .{ .io = testing.io, .argv = &.{"cat"} };
    defer echo.deinit();
    // It repeats the greeting, which looks right, and then the question, which does not.
    try testing.expectError(error.BadAnswer, unwrap(try echo.ask(state.allocator(), .{ .list = .{} })));
}
