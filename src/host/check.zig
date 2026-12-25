//! `zbook test`: compares the HTML of each story with a stored copy. In a browser, it does the story's steps,
//! looks for mistakes in accessibility, and compares a screenshot.
const std = @import("std");
const site = @import("site");
const diff = @import("diff.zig");
const png = @import("png.zig");
const report = @import("report.zig");
const server = @import("server.zig");
const Browser = @import("Browser.zig");
const Renderer = @import("Renderer.zig");
const Workshop = @import("Workshop.zig");
const protocol = @import("zbook").protocol;

pub const Options = struct {
    /// Where the stored copies are, one file for each story.
    snapshots: []const u8 = "snapshots",
    /// Stores what the stories look like now, instead of comparing.
    update: bool = false,
    /// Only stories whose id has one of these in it. All, when empty.
    only: []const []const u8 = &.{},
    /// Whether to do what needs a browser.
    browser: bool = true,
    screenshots: bool = false,
    /// How many stories to test at a time. Each needs a renderer and a browser.
    jobs: usize = 1,
    /// Where to put a page that shows changed screenshots.
    review: []const u8 = ".zig-cache/zbook/review",
};

pub const Result = struct {
    /// The id of a story.
    story: []const u8,
    check: enum { markup, page, steps, accessibility, screenshot } = .markup,
    state: enum { passed, updated, skipped, failed },
    message: []const u8 = "",
};

pub const Report = union(enum) {
    results: []const Result,
    /// Nothing could be tested.
    problem: []const u8,
};

/// The report lives in `arena`.
pub fn run(arena: std.mem.Allocator, io: std.Io, workshop: *Workshop, options: Options) !Report {
    const now = try workshop.view(arena);
    defer workshop.release(now);
    if (now.problem) |problem| return .{ .problem = problem };
    const index = now.build.?.index;
    var chosen: std.ArrayList(protocol.StoryInfo) = .empty;
    for (index.stories) |s| if (isChosen(options.only, s.id)) try chosen.append(arena, s);
    if (chosen.items.len == 0) return .{ .problem = "No story matches." };

    const cwd = std.Io.Dir.cwd();
    if (options.update) try cwd.createDirPath(io, options.snapshots);
    var stored: ?std.Io.Dir = cwd.openDir(io, options.snapshots, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => null,
        else => return .{ .problem = try std.fmt.allocPrint(arena, "The directory \"{s}\" cannot be opened: {t}", .{ options.snapshots, e }) },
    };
    defer if (stored) |*dir| dir.close(io);
    if (options.screenshots) {
        cwd.deleteTree(io, options.review) catch {};
        try cwd.createDirPath(io, options.review);
    }

    const port = if (!options.browser) 0 else server.start(workshop.gpa, io, .{ .workshop = workshop }) catch |e|
        return .{ .problem = try std.fmt.allocPrint(arena, "The stories could not be served to a browser: {t}", .{e}) };
    var work: Work = .{ .arena = arena, .io = io, .options = options, .stories = chosen.items, .found = try arena.alloc([]const Result, chosen.items.len), .stored = stored, .port = port };
    @memset(work.found, &.{});
    const workers = try arena.alloc(Worker, @max(1, @min(options.jobs, chosen.items.len)));
    for (workers, 0..) |*w, i| w.* = .{
        .work = &work,
        .gpa = workshop.gpa,
        .renderer = .{ .io = io, .argv = now.build.?.renderer.argv, .echo = false },
        .profile = try std.fmt.allocPrint(arena, "{s}/chrome-{d}", .{ workshop.store, i }),
    };
    defer for (workers) |*w| w.deinit();
    // Asked before anything is tested, so that a missing browser is one message.
    if (options.browser) workers[0].start() catch return .{ .problem = no_browser };
    const threads = try arena.alloc(std.Thread, workers.len - 1);
    var running: usize = 0;
    for (threads, workers[1..]) |*thread, *w| {
        // Fewer workers do the same work.
        thread.* = std.Thread.spawn(.{}, Worker.run, .{w}) catch break;
        running += 1;
    }
    workers[0].run();
    for (threads[0..running]) |thread| thread.join();
    if (work.failure) |e| return e;

    var results: std.ArrayList(Result) = .empty;
    for (work.found) |found| try results.appendSlice(arena, found);
    if (options.screenshots) try writeReview(arena, io, options.review, results.items);
    // With a filter, the other copies are not in question.
    if (stored) |dir| if (options.only.len == 0) try results.appendSlice(arena, try leftovers(arena, io, dir, index.stories, options.update));
    return .{ .results = results.items };
}

fn writeReview(arena: std.mem.Allocator, io: std.Io, path: []const u8, results: []const Result) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    var changed: std.ArrayList(Result) = .empty;
    for (results) |r| if (r.check == .screenshot and r.state == .failed) {
        dir.access(io, try std.fmt.allocPrint(arena, "{s}.after.png", .{r.story}), .{}) catch continue;
        try changed.append(arena, r);
    };
    if (changed.items.len == 0) return;
    var page: std.Io.Writer.Allocating = .init(arena);
    try report.review(&page.writer, changed.items);
    try dir.writeFile(io, .{ .sub_path = "index.html", .data = page.written() });
}

/// Stored copies of stories that no longer exist.
fn leftovers(arena: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, stories: []const protocol.StoryInfo, update: bool) ![]const Result {
    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        const id = std.mem.cutSuffix(u8, entry.name, ".html") orelse std.mem.cutSuffix(u8, entry.name, ".png") orelse continue;
        // Others are not zbook's.
        if (std.mem.indexOf(u8, id, "--") == null or site.find(stories, id) != null) continue;
        try names.append(arena, try arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    const gone = try arena.alloc(Result, names.items.len);
    for (gone, names.items) |*g, name| {
        if (update) try dir.deleteFile(io, name);
        g.* = .{
            .story = std.fs.path.stem(name),
            .check = if (std.mem.endsWith(u8, name, ".png")) .screenshot else .markup,
            .state = if (update) .updated else .failed,
            .message = if (update) "Removed the stored copy: the story is gone." else "There is a stored copy, but no such story. To remove the copy, run zbook test --update",
        };
    }
    return gone;
}

const no_browser = "This needs Chrome or Chromium, and none could be started. Install one, or set CHROME to its path. To leave out what needs a browser, use --no-browser.";

/// What the workers share.
const Work = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    options: Options,
    stories: []const protocol.StoryInfo,
    /// The results of each story.
    found: [][]const Result,
    stored: ?std.Io.Dir,
    port: u16,
    next: std.atomic.Value(usize) = .init(0),
    mutex: std.Io.Mutex = .init,
    /// Something that is no story's fault, such as a full disk.
    failure: ?anyerror = null,
};

/// Tests one story after the other, with a renderer and a browser of its own. A story can bring down
/// either, and the next one gets a fresh one.
const Worker = struct {
    work: *Work,
    gpa: std.mem.Allocator,
    renderer: Renderer,
    profile: []const u8,
    browser: ?Browser = null,

    fn start(w: *Worker) !void {
        if (w.browser == null) w.browser = try .start(w.gpa, w.work.io, w.profile);
    }

    fn stop(w: *Worker) void {
        if (w.browser) |*b| b.deinit();
        w.browser = null;
    }

    fn deinit(w: *Worker) void {
        w.stop();
        w.renderer.deinit();
    }

    fn run(w: *Worker) void {
        const work = w.work;
        while (true) {
            const i = work.next.fetchAdd(1, .monotonic);
            if (i >= work.stories.len) return;
            work.found[i] = w.story(work.stories[i]) catch |e| {
                work.mutex.lockUncancelable(work.io);
                defer work.mutex.unlock(work.io);
                work.failure = e;
                return;
            };
        }
    }

    fn story(w: *Worker, s: protocol.StoryInfo) ![]const Result {
        // Screenshots are large, so only the results are kept.
        var state: std.heap.ArenaAllocator = .init(w.gpa);
        defer state.deinit();
        var visit: Visit = .{ .worker = w, .arena = state.allocator(), .story = s };
        if (try visit.markup()) {
            if (w.work.options.browser) try visit.inBrowser() else {
                if (s.steps.len > 0) try visit.add(.steps, .skipped, "");
                try visit.add(.accessibility, .skipped, "");
            }
        }
        const kept = try w.work.arena.dupe(Result, visit.results.items);
        for (kept) |*r| r.message = try w.work.arena.dupe(u8, std.mem.trimEnd(u8, r.message, "\n"));
        return kept;
    }
};

const Visit = struct {
    worker: *Worker,
    arena: std.mem.Allocator,
    story: protocol.StoryInfo,
    results: std.ArrayList(Result) = .empty,
    /// What a browser that stops was busy with.
    doing: @FieldType(Result, "check") = .page,

    fn add(v: *Visit, check: @FieldType(Result, "check"), state: @FieldType(Result, "state"), message: []const u8) !void {
        try v.results.append(v.arena, .{ .story = v.story.id, .check = check, .state = state, .message = message });
    }

    /// Returns whether the story rendered.
    fn markup(v: *Visit) !bool {
        const html = switch (try v.worker.renderer.ask(v.arena, .{ .render = .{ .id = v.story.id } })) {
            .answer => |answer| switch (answer) {
                .rendered => |rendered| rendered.html,
                .failure => |f| return v.broken(f.message),
                else => return v.broken(Renderer.explain(error.BadAnswer)),
            },
            .problem => |p| return v.broken(try std.fmt.allocPrint(v.arena, "{s}\n{s}", .{ Renderer.explain(p.cause), p.output })),
        };
        const now = try std.fmt.allocPrint(v.arena, "{s}\n", .{try site.format.exact(v.arena, html)});
        const before = try v.read("html");
        if (before) |text| if (std.mem.eql(u8, text, now)) {
            try v.add(.markup, .passed, "");
            return true;
        };
        if (!v.worker.work.options.update) {
            try v.add(.markup, .failed, if (before) |text| try diff.lines(v.arena, text, now) else "There is no stored copy yet. To store one, run zbook test --update");
        } else try v.store("html", now, .markup, before == null);
        return true;
    }

    fn broken(v: *Visit, message: []const u8) !bool {
        try v.add(.markup, .failed, message);
        return false;
    }

    fn file(v: *Visit, ending: []const u8) ![]const u8 {
        return std.fmt.allocPrint(v.arena, "{s}.{s}", .{ v.story.id, ending });
    }

    fn read(v: *Visit, ending: []const u8) !?[]const u8 {
        const dir = v.worker.work.stored orelse return null;
        return dir.readFileAlloc(v.worker.work.io, try v.file(ending), v.arena, .unlimited) catch |e| if (e == error.FileNotFound) null else e;
    }

    fn store(v: *Visit, ending: []const u8, data: []const u8, check: @FieldType(Result, "check"), is_first: bool) !void {
        try v.worker.work.stored.?.writeFile(v.worker.work.io, .{ .sub_path = try v.file(ending), .data = data });
        try v.add(check, .updated, if (is_first) "Stored a first copy." else "Stored a new copy.");
    }

    fn inBrowser(v: *Visit) !void {
        v.look() catch |e| switch (e) {
            error.NoBrowser => try v.add(v.doing, .failed, "The browser stopped, and no other could be started."),
            error.Refused => try v.add(v.doing, .failed, try std.fmt.allocPrint(v.arena, "The browser reported: {s}", .{v.worker.browser.?.refusal})),
            error.Stopped, error.TimedOut => {
                try v.add(v.doing, .failed, if (e == error.Stopped) "The browser stopped." else "The page did not answer in time.");
                v.worker.stop();
            },
            else => return e,
        };
    }

    fn look(v: *Visit) !void {
        const options = v.worker.work.options;
        const arena = v.arena;
        const s = v.story;
        try v.worker.start();
        const size = site.canvas.size(site.canvas.default(site.canvas.tools[0], s.canvas)) orelse site.canvas.Size{ .width = 1280, .height = 720 };
        const origin = try std.fmt.allocPrint(arena, "http://localhost:{d}", .{v.worker.work.port});
        var page: Browser.Page = try .open(&v.worker.browser.?, arena, try std.fmt.allocPrint(arena, "{s}/preview/{s}", .{ origin, s.id }), size.width, size.height);
        defer if (v.worker.browser != null) page.close(arena);

        v.doing = .accessibility;
        _ = try page.evaluate(arena, awake);
        _ = try page.evaluate(arena, comptime site.embedded("roles.js"));
        _ = try page.evaluate(arena, comptime site.embedded("accessibility.js"));
        const before = try v.problems(&page);
        var done = true;
        if (s.steps.len > 0) {
            v.doing = .steps;
            const failed = try page.evaluate(arena, "zbookSteps()");
            if (Browser.get(failed, &.{"step"})) |number| {
                done = false;
                const i: usize = @intCast(number.integer);
                var out: std.Io.Writer.Allocating = .init(arena);
                try out.writer.print("Step {d}: ", .{i + 1});
                try site.steps.write(&out.writer, s.steps[i]);
                try out.writer.print("\n  {s}", .{Browser.text(failed, &.{"reason"})});
                try v.add(.steps, .failed, out.written());
            } else try v.add(.steps, .passed, "");
        }
        v.doing = .accessibility;
        // Steps open menus and show errors, which can have mistakes of their own.
        const after = if (s.steps.len > 0) try v.problems(&page) else before;
        var list: std.ArrayList(u8) = .empty;
        for (before) |p| try list.print(arena, "{s}\n", .{p});
        for (after) |p| {
            const known = for (before) |b| {
                if (std.mem.eql(u8, b, p)) break true;
            } else false;
            if (!known) try list.print(arena, "After the steps: {s}\n", .{p});
        }
        try v.add(.accessibility, if (list.items.len > 0) .failed else .passed, list.items);

        v.doing = .screenshot;
        // After a failed step the page is not what it should show.
        if (options.screenshots and !s.screenshot.skip and done) try v.screenshot(&page);
        v.doing = .page;
        for (page.thrown.items) |thrown| try v.add(.page, .failed, try std.mem.replaceOwned(u8, arena, thrown, origin, ""));
    }

    fn problems(v: *Visit, page: *Browser.Page) ![]const []const u8 {
        var call: std.Io.Writer.Allocating = .init(v.arena);
        try call.writer.writeAll("zbookAccessibility(");
        try std.json.Stringify.value(v.story.ignored_rules, .{}, &call.writer);
        try call.writer.writeAll(")");
        const found = try page.evaluate(v.arena, call.written());
        if (found != .array) return &.{};
        const list = try v.arena.alloc([]const u8, found.array.items.len);
        for (list, found.array.items) |*to, p| to.* = try std.fmt.allocPrint(v.arena, "{s} ({s})", .{ Browser.text(p, &.{"message"}), Browser.text(p, &.{"rule"}) });
        return list;
    }

    fn screenshot(v: *Visit, page: *Browser.Page) !void {
        const arena = v.arena;
        var call: std.Io.Writer.Allocating = .init(arena);
        try call.writer.print("({s})(", .{settle});
        try std.json.Stringify.value(v.story.screenshot.mask, .{}, &call.writer);
        try call.writer.writeAll(")");
        const size = try page.evaluate(arena, call.written());
        const taken = try page.call(arena, "Page.captureScreenshot", .{ .format = "png", .captureBeyondViewport = true, .clip = .{
            .x = 0,
            .y = 0,
            .width = Browser.get(size, &.{"width"}) orelse return error.Stopped,
            .height = Browser.get(size, &.{"height"}) orelse return error.Stopped,
            .scale = 1,
        } });
        const encoded = Browser.text(taken, &.{"data"});
        const decoder = std.base64.standard.Decoder;
        const plain = try arena.alloc(u8, decoder.calcSizeForSlice(encoded) catch return error.Stopped);
        decoder.decode(plain, encoded) catch return error.Stopped;
        const source = v.worker.browser.?.version;
        const now = png.withSource(arena, plain, source) catch return error.Stopped;

        const old = try v.read("png");
        const message = if (old) |before|
            try v.difference(before, now) orelse return v.add(.screenshot, .passed, "")
        else
            "There is no stored copy yet. To store one, run zbook test --screenshots --update";
        if (v.worker.work.options.update) return v.store("png", now, .screenshot, old == null);
        if (old) |before| {
            var dir = try std.Io.Dir.cwd().openDir(v.worker.work.io, v.worker.work.options.review, .{});
            defer dir.close(v.worker.work.io);
            try dir.writeFile(v.worker.work.io, .{ .sub_path = try v.file("before.png"), .data = before });
            try dir.writeFile(v.worker.work.io, .{ .sub_path = try v.file("after.png"), .data = now });
        }
        try v.add(.screenshot, .failed, message);
    }

    /// Says what changed, or returns null when it is within what the story allows.
    fn difference(v: *Visit, before: []const u8, now: []const u8) !?[]const u8 {
        if (std.mem.eql(u8, before, now)) return null;
        const new = png.decode(v.arena, now) catch |e| return if (e == error.OutOfMemory) e else error.Stopped;
        const old = png.decode(v.arena, before) catch |e| return if (e == error.OutOfMemory) e else "The stored copy is not an image that zbook can read.";
        const made_by = png.sourceOf(before) orelse "another program";
        const browser = v.worker.browser.?.version;
        const note = if (std.mem.eql(u8, made_by, browser)) "" else try std.fmt.allocPrint(v.arena, "\nThe stored copy was made with {s}, and this is {s}. The two can draw differently.", .{ made_by, browser });
        if (old.width != new.width or old.height != new.height)
            return try std.fmt.allocPrint(v.arena, "It was {d}x{d} and is {d}x{d}.{s}", .{ old.width, old.height, new.width, new.height, note });
        const d = png.compare(old, new);
        const total: f64 = @floatFromInt(@as(u64, new.width) * new.height);
        const percent = @as(f64, @floatFromInt(d.pixels)) * 100 / total;
        if (d.pixels == 0 or percent <= v.story.screenshot.tolerance_percent) return null;
        return try std.fmt.allocPrint(v.arena, "{d} pixels differ ({d:.3}%), all within {d}x{d} at {d},{d}.{s}", .{ d.pixels, percent, d.right - d.left, d.bottom - d.top, d.left, d.top, note });
    }
};

/// Waits for a story that a script draws or brings to life. One that takes too long is looked at as it is.
const awake =
    \\(async () => {
    \\  const end = performance.now() + 5000;
    \\  while (document.getElementById("zbook-story") && !document.documentElement.dataset.zbook && performance.now() < end) await new Promise((later) => setTimeout(later, 10));
    \\})()
;

/// Brings a page to rest and covers what the story masks. Gives the size of the page.
const settle =
    \\async (masks) => {
    \\  const style = document.createElement("style");
    \\  style.textContent = "* { caret-color: transparent !important; }";
    \\  document.head.append(style);
    \\  await document.fonts.ready;
    \\  for (const animation of document.getAnimations()) try { animation.finish(); } catch { animation.cancel(); }
    \\  for (const mask of masks) for (const element of document.querySelectorAll(mask)) {
    \\    const { x, y, width, height } = element.getBoundingClientRect();
    \\    const cover = document.createElement("div");
    \\    cover.style.cssText = `all: initial; position: absolute; z-index: 2147483647; background: #f0f; left: ${x + scrollX}px; top: ${y + scrollY}px; width: ${width}px; height: ${height}px`;
    \\    document.documentElement.append(cover);
    \\  }
    \\  await new Promise((drawn) => requestAnimationFrame(() => requestAnimationFrame(drawn)));
    \\  return { width: innerWidth, height: Math.min(10000, Math.max(innerHeight, document.documentElement.scrollHeight)) };
    \\}
;

fn isChosen(only: []const []const u8, id: []const u8) bool {
    for (only) |part| if (std.mem.indexOf(u8, id, part) != null) return true;
    return only.len == 0;
}

const testing = std.testing;

test run {
    const io = testing.io;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const place = try std.fs.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(io, ".", arena), "copies" });
    var workshop: Workshop = .{ .gpa = testing.allocator, .io = io, .store = try tmp.dir.realPathFileAlloc(io, ".", arena), .quiet = true };
    defer workshop.deinit();
    try workshop.load(.{ .file = @import("test_options").renderer_fixture });
    const fine: Options = .{ .snapshots = place, .only = &.{"misbehaving--fine"}, .browser = false };
    var updating = fine;
    updating.update = true;

    try testing.expectEqual(.failed, (try run(arena, io, &workshop, fine)).results[0].state);
    try testing.expectEqual(.updated, (try run(arena, io, &workshop, updating)).results[0].state);
    try testing.expectEqual(.passed, (try run(arena, io, &workshop, fine)).results[0].state);
    // An update leaves alone what has not changed.
    try testing.expectEqual(.passed, (try run(arena, io, &workshop, updating)).results[0].state);

    var copies = try tmp.dir.openDir(io, "copies", .{});
    defer copies.close(io);
    try copies.writeFile(io, .{ .sub_path = "misbehaving--fine.html", .data = "<p>before</p>\n" });
    const changed = (try run(arena, io, &workshop, fine)).results[0];
    try testing.expectEqual(.failed, changed.state);
    try testing.expect(std.mem.startsWith(u8, changed.message, "- <p>before</p>\n+ "));

    try testing.expectEqualStrings("No story matches.", (try run(arena, io, &workshop, .{ .only = &.{"nowhere"} })).problem);

    // A story that crashes fails alone, also when several are tested at once.
    updating.only = &.{ "misbehaving--fine", "misbehaving--exits", "misbehaving--echo" };
    updating.jobs = 3;
    for ((try run(arena, io, &workshop, updating)).results) |r| if (r.check == .markup) {
        const expected: @FieldType(Result, "state") = if (std.mem.eql(u8, r.story, "misbehaving--exits")) .failed else .updated;
        try testing.expectEqual(expected, r.state);
    };
}
