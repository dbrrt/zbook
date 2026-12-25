//! Runs Chrome without a window and talks to it with the DevTools protocol, over a pair of pipes, so that no
//! port is open. Messages are JSON that ends in a zero byte.
const std = @import("std");
const Browser = @This();

gpa: std.mem.Allocator,
io: std.Io,
child: std.process.Child,
/// Chrome keeps its files here. Removed in the end.
profile: []const u8,
last_id: u32 = 0,
/// Bytes that belong to a later message.
pending: std.ArrayList(u8) = .empty,
/// Chrome's own words about the last call it refused.
refusal: []const u8 = "",
/// Its name, its version, and the system it runs on.
version: []const u8 = "",
/// How long one answer may take.
timeout_ms: i64 = 15_000,

pub const Error = error{ OutOfMemory, Stopped, TimedOut, Refused };
const Value = std.json.Value;

/// Finds Chrome, and connects the descriptors it expects to standard input and output.
const launch =
    \\if [ -n "$CHROME" ]; then set -- "$CHROME" "$@"
    \\else
    \\  for c in google-chrome google-chrome-stable chromium chromium-browser chrome \
    \\    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" /Applications/Chromium.app/Contents/MacOS/Chromium; do
    \\    if command -v "$c" >/dev/null 2>&1; then set -- "$c" "$@"; break; fi
    \\  done
    \\fi
    \\case "$1" in --*) exit 127;; esac
    \\exec "$@" 3<&0 4>&1 </dev/null >/dev/null 2>&1
;

/// `profile` must not exist yet, or be left from an earlier run. It is kept as given.
pub fn start(gpa: std.mem.Allocator, io: std.Io, profile: []const u8) error{ OutOfMemory, NoBrowser }!Browser {
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, profile) catch {};
    cwd.createDirPath(io, profile) catch return error.NoBrowser;
    const absolute = cwd.realPathFileAlloc(io, profile, gpa) catch return error.NoBrowser;
    defer gpa.free(absolute);
    const data = try std.fmt.allocPrint(gpa, "--user-data-dir={s}", .{absolute});
    defer gpa.free(data);
    const child = std.process.spawn(io, .{
        .argv = &.{
            "sh",                               "-c",                                    launch,                 "sh",
            "--headless=new",                   "--remote-debugging-pipe",               data,                   "--no-first-run",
            "--no-default-browser-check",       "--disable-background-networking",       "--disable-extensions", "--disable-sync",
            "--disable-component-update",       "--hide-scrollbars",                     "--mute-audio",         "--force-color-profile=srgb",
            "--disable-renderer-backgrounding", "--disable-background-timer-throttling",
        },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .inherit,
    }) catch return error.NoBrowser;
    var b: Browser = .{ .gpa = gpa, .io = io, .child = child, .profile = profile };
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const about = b.call(state.allocator(), null, "Browser.getVersion", .{}) catch {
        b.deinit();
        return error.NoBrowser;
    };
    const builtin = @import("builtin");
    b.version = std.fmt.allocPrint(gpa, "{s} on {t} {t}", .{ text(about, &.{"product"}), builtin.os.tag, builtin.cpu.arch }) catch |e| {
        b.deinit();
        return e;
    };
    return b;
}

pub fn deinit(b: *Browser) void {
    b.child.kill(b.io);
    b.pending.deinit(b.gpa);
    b.gpa.free(b.version);
    // Its helper processes may still be writing for a moment.
    for (0..20) |_| {
        std.Io.Dir.cwd().deleteTree(b.io, b.profile) catch {};
        std.Io.Dir.cwd().access(b.io, b.profile, .{}) catch return;
        std.Io.sleep(b.io, .fromMilliseconds(50), .awake) catch return;
    }
}

/// A page of its own, which shares nothing with other pages.
pub const Page = struct {
    browser: *Browser,
    context: []const u8,
    session: []const u8,
    /// What the page's scripts threw and did not catch.
    thrown: std.ArrayList([]const u8) = .empty,

    /// Loads `url`, with everything it refers to.
    pub fn open(b: *Browser, arena: std.mem.Allocator, url: []const u8, width: u32, height: u32) Error!Page {
        const context = text(try b.call(arena, null, "Target.createBrowserContext", .{}), &.{"browserContextId"});
        const target = text(try b.call(arena, null, "Target.createTarget", .{ .url = "about:blank", .browserContextId = context }), &.{"targetId"});
        const session = text(try b.call(arena, null, "Target.attachToTarget", .{ .targetId = target, .flatten = true }), &.{"sessionId"});
        var p: Page = .{ .browser = b, .context = context, .session = session };
        _ = try p.call(arena, "Page.enable", .{});
        _ = try p.call(arena, "Runtime.enable", .{});
        _ = try p.call(arena, "Page.setLifecycleEventsEnabled", .{ .enabled = true });
        _ = try p.call(arena, "Emulation.setDeviceMetricsOverride", .{ .width = width, .height = height, .deviceScaleFactor = 1, .mobile = false });
        _ = try p.call(arena, "Emulation.setEmulatedMedia", .{ .features = .{
            .{ .name = "prefers-reduced-motion", .value = "reduce" },
            .{ .name = "prefers-color-scheme", .value = "light" },
        } });
        const loader = text(try p.call(arena, "Page.navigate", .{ .url = url }), &.{"loaderId"});
        const deadline = b.now() + b.timeout_ms;
        while (true) {
            const event = try b.read(arena, deadline);
            try p.notice(arena, event);
            if (std.mem.eql(u8, text(event, &.{"method"}), "Page.lifecycleEvent") and
                std.mem.eql(u8, text(event, &.{ "params", "name" }), "load") and
                std.mem.eql(u8, text(event, &.{ "params", "loaderId" }), loader)) return p;
        }
    }

    pub fn close(p: *Page, arena: std.mem.Allocator) void {
        _ = p.browser.call(arena, null, "Target.disposeBrowserContext", .{ .browserContextId = p.context }) catch {};
    }

    pub fn call(p: *Page, arena: std.mem.Allocator, method: []const u8, params: anytype) Error!Value {
        const id = try p.browser.send(arena, p.session, method, params);
        const deadline = p.browser.now() + p.browser.timeout_ms;
        while (true) {
            const message = try p.browser.read(arena, deadline);
            try p.notice(arena, message);
            if (try p.browser.answers(arena, message, id)) |result| return result;
        }
    }

    /// What `expression` gives, once it is there, as JSON.
    pub fn evaluate(p: *Page, arena: std.mem.Allocator, expression: []const u8) Error!Value {
        const result = try p.call(arena, "Runtime.evaluate", .{ .expression = expression, .awaitPromise = true, .returnByValue = true });
        if (get(result, &.{"exceptionDetails"})) |e| {
            p.browser.refusal = describe(e);
            return error.Refused;
        }
        return get(result, &.{ "result", "value" }) orelse .null;
    }

    fn notice(p: *Page, arena: std.mem.Allocator, message: Value) Error!void {
        const method = text(message, &.{"method"});
        if (!std.mem.eql(u8, text(message, &.{"sessionId"}), p.session)) return;
        if (std.mem.eql(u8, method, "Runtime.exceptionThrown")) {
            try p.thrown.append(arena, describe(get(message, &.{ "params", "exceptionDetails" }) orelse .null));
        } else if (std.mem.eql(u8, method, "Page.javascriptDialogOpening")) {
            // A dialog stops the page until someone answers.
            _ = try p.browser.send(arena, p.session, "Page.handleJavaScriptDialog", .{ .accept = true });
        }
    }

    fn describe(details: Value) []const u8 {
        const long = text(details, &.{ "exception", "description" });
        return if (long.len > 0) long else text(details, &.{"text"});
    }
};

fn call(b: *Browser, arena: std.mem.Allocator, session: ?[]const u8, method: []const u8, params: anytype) Error!Value {
    const id = try b.send(arena, session, method, params);
    const deadline = b.now() + b.timeout_ms;
    while (true) if (try b.answers(arena, try b.read(arena, deadline), id)) |result| return result;
}

fn send(b: *Browser, arena: std.mem.Allocator, session: ?[]const u8, method: []const u8, params: anytype) Error!u32 {
    b.last_id += 1;
    var out: std.Io.Writer.Allocating = .init(arena);
    // An empty literal is a tuple, which would become a list.
    const named = if (@typeInfo(@TypeOf(params)).@"struct".is_tuple) struct {}{} else params;
    std.json.Stringify.value(.{ .id = b.last_id, .method = method, .params = named, .sessionId = session }, .{ .emit_null_optional_fields = false }, &out.writer) catch return error.OutOfMemory;
    out.writer.writeByte(0) catch return error.OutOfMemory;
    b.child.stdin.?.writeStreamingAll(b.io, out.written()) catch return error.Stopped;
    return b.last_id;
}

fn answers(b: *Browser, arena: std.mem.Allocator, message: Value, id: u32) Error!?Value {
    const own = get(message, &.{"id"}) orelse return null;
    if (own != .integer or own.integer != id) return null;
    if (get(message, &.{"error"})) |e| {
        b.refusal = try arena.dupe(u8, text(e, &.{"message"}));
        return error.Refused;
    }
    return get(message, &.{"result"}) orelse .null;
}

fn read(b: *Browser, arena: std.mem.Allocator, deadline: i64) Error!Value {
    var searched: usize = 0;
    const fd = b.child.stdout.?.handle;
    while (true) {
        if (std.mem.indexOfScalarPos(u8, b.pending.items, searched, 0)) |end| {
            const message = std.json.parseFromSliceLeaky(Value, arena, b.pending.items[0..end], .{ .allocate = .alloc_always }) catch |e|
                return if (e == error.OutOfMemory) error.OutOfMemory else error.Stopped;
            b.pending.replaceRangeAssumeCapacity(0, end + 1, &.{});
            return message;
        }
        searched = b.pending.items.len;
        const left = deadline - b.now();
        if (left <= 0) return error.TimedOut;
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        if ((std.posix.poll(&fds, @intCast(left)) catch return error.Stopped) == 0) return error.TimedOut;
        try b.pending.ensureUnusedCapacity(b.gpa, 64 * 1024);
        const n = std.posix.read(fd, b.pending.unusedCapacitySlice()) catch return error.Stopped;
        if (n == 0) return error.Stopped;
        b.pending.items.len += n;
    }
}

fn now(b: *Browser) i64 {
    return std.Io.Clock.awake.now(b.io).toMilliseconds();
}

/// The value at the end of `path`, if there is one.
pub fn get(value: Value, path: []const []const u8) ?Value {
    var at = value;
    for (path) |name| {
        if (at != .object) return null;
        at = at.object.get(name) orelse return null;
    }
    return at;
}

/// The string at the end of `path`, or an empty one.
pub fn text(value: Value, path: []const []const u8) []const u8 {
    const found = get(value, path) orelse return "";
    return if (found == .string) found.string else "";
}
