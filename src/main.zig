const std = @import("std");
const zbook = @import("zbook");
const Workshop = @import("host/Workshop.zig");
const checking = @import("host/check.zig");
const exporting = @import("host/export.zig");
const project = @import("host/project.zig");
const server = @import("host/server.zig");
const reporting = @import("host/report.zig");
const scaffold = @import("scaffold.zig");

const usage =
    \\Usage: zbook <command>
    \\
    \\  init [directory]   Add zbook and a first story to a project
    \\      --zbook <path>   Use a local copy of zbook instead of downloading it
    \\  migrate            Read the settings of a Storybook project, and list what does not carry over
    \\  dev                Show the stories in this project in the browser, and rebuild on changes
    \\      --port <number>  Default: 6006
    \\  build              Write the stories as a website for any static host
    \\      --out <path>     Default: zbook-site
    \\      --no-wasm        Leave out controls and search, which need WebAssembly
    \\  test [part of id]  Compare the HTML of the stories with stored copies. In Chrome, do their
    \\                       steps and check their accessibility
    \\      --screenshots    Compare pictures of the stories, too
    \\      --update         Store what has changed
    \\      --snapshots <path>
    \\                       Where the copies are. Default: snapshots
    \\      --no-browser     Leave out what needs Chrome
    \\      --jobs <number>  How many stories to test at a time
    \\      --junit <path>   Write the results as JUnit XML
    \\      --json <path>    Write the results as JSON
    \\  help               Show this text
    \\
;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const command = if (args.len > 1) args[1] else "help";
    const rest = args[@min(2, args.len)..];
    if (std.mem.eql(u8, command, "dev")) return dev(init, rest);
    if (std.mem.eql(u8, command, "build")) return build(init, rest);
    if (std.mem.eql(u8, command, "test")) return check(init, rest);
    if (std.mem.eql(u8, command, "init")) return start(init, rest);
    if (std.mem.eql(u8, command, "migrate")) return migrate(init, rest);
    if (std.mem.eql(u8, command, "help") or std.mem.eql(u8, command, "--help") or std.mem.eql(u8, command, "-h"))
        return std.Io.File.stdout().writeStreamingAll(init.io, usage);
    fail("There is no command \"{s}\".\n\n{s}", .{ command, usage });
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt ++ "\n", args);
    std.process.exit(1);
}

fn start(init: std.process.Init, args: []const [:0]const u8) !void {
    var directory: []const u8 = ".";
    var local: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--zbook")) {
            i += 1;
            local = if (i < args.len) args[i] else fail("--zbook needs a path.", .{});
        } else if (args[i][0..].len > 0 and args[i][0] != '-') {
            directory = args[i];
        } else fail("zbook init does not know \"{s}\".", .{args[i]});
    }
    scaffold.create(init, directory, local) catch |e| switch (e) {
        error.AlreadyAProject => fail("{s}", .{scaffold.existing_project_help}),
        error.FetchFailed => fail("zbook could not be downloaded. If you have a local copy, pass it with --zbook <path>.", .{}),
        else => return e,
    };
    std.debug.print("Created src/button.zig and src/button.stories.zig. Next, run: {s}zbook dev\n", .{
        if (std.mem.eql(u8, directory, ".")) "" else try std.fmt.allocPrint(init.arena.allocator(), "cd {s} && ", .{directory}),
    });
}

fn migrate(init: std.process.Init, args: []const [:0]const u8) !void {
    if (args.len > 0) fail("zbook migrate does not know \"{s}\".", .{args[0]});
    const done = project.Project.migrate(init.gpa, init.io) catch |e| switch (e) {
        error.NoRuntime => fail("zbook migrate needs Node or Bun.", .{}),
        else => return e,
    };
    if (!done) std.process.exit(1);
}

fn dev(init: std.process.Init, args: []const [:0]const u8) !void {
    var port: u16 = 6006;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (!std.mem.eql(u8, args[i], "--port")) fail("zbook dev does not know \"{s}\".", .{args[i]});
        i += 1;
        if (i == args.len) fail("--port needs a number.", .{});
        port = std.fmt.parseInt(u16, args[i], 10) catch 0;
        if (port == 0) fail("\"{s}\" is not a port. Give a number from 1 to 65535.", .{args[i]});
    }
    // Asked before anything is written: the port also names this zbook's own directory.
    if (server.isTaken(init.io, port)) portInUse(port);
    const work = openProject(init, fail);
    const store = try std.fmt.allocPrint(init.arena.allocator(), "{s}/{d}", .{ work.home(), port });
    std.Io.Dir.cwd().deleteTree(init.io, store) catch {};
    var workshop: Workshop = .{ .gpa = init.gpa, .io = init.io, .store = store };

    var watcher: Watcher = .{ .gpa = init.gpa, .io = init.io, .project = work, .workshop = &workshop };
    try watcher.init();
    const thread = try std.Thread.spawn(.{}, Watcher.run, .{&watcher});
    thread.detach();
    var session: [4]u8 = undefined;
    init.io.random(&session);
    server.run(init.gpa, init.io, .{ .workshop = &workshop, .session = @bitCast(session) }, port) catch |e| switch (e) {
        error.AddressInUse => portInUse(port),
        else => return e,
    };
}

fn build(init: std.process.Init, args: []const [:0]const u8) !void {
    var options: exporting.Options = .{ .out = "zbook-site", .interactive = true };
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--no-wasm")) {
            options.interactive = false;
        } else if (std.mem.eql(u8, args[i], "--out")) {
            i += 1;
            options.out = if (i < args.len) args[i] else fail("--out needs a path.", .{});
        } else fail("zbook build does not know \"{s}\".", .{args[i]});
    }
    const work = openProject(init, fail);
    var token: [4]u8 = undefined;
    init.io.random(&token);
    const store = try std.fmt.allocPrint(init.arena.allocator(), "{s}/build-{x}", .{ work.home(), token });
    const written = writeSite(init, work, store, &options);
    // Leaving the process skips what is deferred.
    std.Io.Dir.cwd().deleteTree(init.io, store) catch {};
    const count = written catch |e| switch (e) {
        error.Failed => std.process.exit(1),
        else => return e,
    };
    std.debug.print("Wrote {d} {s} to {s}.\n", .{ count, if (count == 1) "story" else "stories", options.out });
}

/// Says what went wrong before it returns `error.Failed`.
fn writeSite(init: std.process.Init, work: project.Project, store: []const u8, options: *exporting.Options) !usize {
    std.debug.print("Building the stories...\n", .{});
    var workshop: Workshop = .{ .gpa = init.gpa, .io = init.io, .store = store };
    defer workshop.deinit();
    switch (work.build(store, .production) catch |e| return complain("The stories did not build. {t}", .{e})) {
        .built => |program| try workshop.load(program),
        .failed => |messages| return complain("{s}\nThe stories did not build.", .{messages}),
    }
    // Only Zig stories can answer inside a browser.
    if (work.language != .zig) options.interactive = false;
    if (options.interactive) {
        std.debug.print("Building them for WebAssembly...\n", .{});
        if (work.buildStep("zbook-wasm") catch |e| return complain("The stories did not build for WebAssembly. {t}", .{e})) |messages|
            return complain("{s}\nThe stories did not build for WebAssembly, which controls and search on a static site need. To leave those out, use --no-wasm.", .{messages});
    }
    return exporting.run(init.gpa, init.io, &workshop, options.*) catch |e| switch (e) {
        error.NotOurs => complain("\"{s}\" has files that zbook did not write, so nothing was changed. Choose another directory with --out.", .{options.out}),
        else => e,
    };
}

fn complain(comptime message: []const u8, args: anytype) error{Failed} {
    std.debug.print(message ++ "\n", args);
    return error.Failed;
}

/// Exits with 1 when a story fails, and with 2 when the stories could not be tested.
fn check(init: std.process.Init, args: []const [:0]const u8) !void {
    const arena = init.arena.allocator();
    var options: checking.Options = .{};
    // Each job runs a browser, which has several processes of its own.
    options.jobs = std.math.clamp((std.Thread.getCpuCount() catch 2) / 2, 1, 6);
    var junit: ?[]const u8 = null;
    var json: ?[]const u8 = null;
    var only: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--update")) {
            options.update = true;
        } else if (std.mem.eql(u8, args[i], "--no-browser")) {
            options.browser = false;
        } else if (std.mem.eql(u8, args[i], "--screenshots")) {
            options.screenshots = true;
        } else if (std.mem.eql(u8, args[i], "--snapshots")) {
            options.snapshots = argument(args, &i);
        } else if (std.mem.eql(u8, args[i], "--junit")) {
            junit = argument(args, &i);
        } else if (std.mem.eql(u8, args[i], "--json")) {
            json = argument(args, &i);
        } else if (std.mem.eql(u8, args[i], "--jobs")) {
            options.jobs = std.fmt.parseInt(usize, argument(args, &i), 10) catch 0;
            if (options.jobs == 0 or options.jobs > 64) unable("--jobs needs a number from 1 to 64.", .{});
        } else if (std.mem.startsWith(u8, args[i], "-") or args[i].len == 0) {
            unable("zbook test does not know \"{s}\".", .{args[i]});
        } else try only.append(arena, args[i]);
    }
    options.only = only.items;
    if (options.screenshots and !options.browser) unable("--screenshots needs a browser, which --no-browser leaves out.", .{});
    std.debug.print("Building the stories...\n", .{});
    const work = openProject(init, unable);
    var token: [4]u8 = undefined;
    init.io.random(&token);
    const store = try std.fmt.allocPrint(arena, "{s}/test-{x}", .{ work.home(), token });
    options.review = try std.fmt.allocPrint(arena, "{s}/review", .{work.home()});
    const built = switch (work.build(store, .development) catch |e| unable("The stories did not build. {t}", .{e})) {
        .built => |program| program,
        .failed => |messages| {
            std.Io.Dir.cwd().deleteTree(init.io, store) catch {};
            unable("{s}\nThe stories did not build.", .{messages});
        },
    };
    var workshop: Workshop = .{ .gpa = init.gpa, .io = init.io, .store = store, .quiet = true };
    workshop.load(built) catch |e| unable("The stories could not be loaded: {t}", .{e});
    const report = checking.run(arena, init.io, &workshop, options);
    // The server still runs, so the stories stay loaded. The process is about to end.
    std.Io.Dir.cwd().deleteTree(init.io, store) catch {};
    const results = switch (report catch |e| unable("The stories could not be tested: {t}", .{e})) {
        .results => |results| results,
        .problem => |problem| unable("{s}", .{problem}),
    };
    inline for (.{ .{ junit, reporting.junit }, .{ json, reporting.json } }) |wanted| if (wanted[0]) |path| {
        var text: std.Io.Writer.Allocating = .init(arena);
        try wanted[1](&text.writer, results);
        if (std.fs.path.dirname(path)) |parent| std.Io.Dir.cwd().createDirPath(init.io, parent) catch {};
        std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = text.written() }) catch |e| unable("\"{s}\" cannot be written: {t}", .{ path, e });
    };
    var counts = [_]usize{0} ** 4;
    var pictures = false;
    for (results) |r| {
        counts[@intFromEnum(r.state)] += 1;
        if (r.check == .screenshot and r.state == .failed) pictures = true;
        if (r.state == .failed or r.state == .updated) std.debug.print("\n{s} {s} ({t})\n{s}\n", .{ if (r.state == .failed) "FAILED " else "UPDATED", r.story, r.check, std.mem.trimEnd(u8, r.message, "\n") });
    }
    std.debug.print("\n{d} passed, {d} updated, {d} skipped, {d} failed.\n", .{ counts[0], counts[1], counts[2], counts[3] });
    if (pictures) std.debug.print("To see the pictures that changed, open {s}/index.html\n", .{options.review});
    std.process.exit(if (counts[3] > 0) 1 else 0);
}

/// The value that follows an option.
fn argument(args: []const [:0]const u8, i: *usize) []const u8 {
    i.* += 1;
    return if (i.* < args.len) args[i.*] else unable("{s} needs a value.", .{args[i.* - 1]});
}

fn unable(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt ++ "\n", args);
    std.process.exit(2);
}

fn openProject(init: std.process.Init, comptime stop: fn (comptime []const u8, anytype) noreturn) project.Project {
    return project.Project.open(init.gpa, init.io) catch |e| stop("This project cannot be read: {t}", .{e});
}

fn portInUse(port: u16) noreturn {
    fail("Port {d} is in use. Choose another with --port.", .{port});
}

/// Rebuilds the stories when a file in the project changes.
const Watcher = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    project: project.Project,
    workshop: *Workshop,
    dir: std.Io.Dir = undefined,
    built: u64 = 0,

    const interval_ms = 200;

    /// Does the first build.
    fn init(w: *Watcher) !void {
        w.dir = try std.Io.Dir.cwd().openDir(w.io, ".", .{ .iterate = true });
        w.built = try project.fingerprint(w.gpa, w.io, w.dir);
        try w.rebuild();
    }

    fn run(w: *Watcher) void {
        var seen = w.built;
        while (true) {
            std.Io.sleep(w.io, .fromMilliseconds(interval_ms), .awake) catch return;
            const now = project.fingerprint(w.gpa, w.io, w.dir) catch continue;
            // Waits for a quiet moment, since one save can touch several files. Taken before the build,
            // so that an edit made during it starts another.
            defer seen = now;
            if (now == w.built or now != seen) continue;
            w.built = now;
            w.rebuild() catch |e| std.debug.print("The stories could not be rebuilt: {t}\n", .{e});
        }
    }

    fn rebuild(w: *Watcher) !void {
        std.debug.print("Building the stories...\n", .{});
        switch (try w.project.buildWith(w.workshop.store, .development, true)) {
            .built => |program| try w.workshop.load(program),
            .failed => |messages| {
                defer w.gpa.free(messages);
                try w.workshop.fail(messages);
            },
        }
        // Only this thread changes these.
        if (w.workshop.problem) |problem| return std.debug.print("{s}\nThe stories did not build. Waiting for a change.\n", .{problem});
        const count = w.workshop.current.?.index.stories.len;
        std.debug.print("Showing {d} {s}.\n", .{ count, if (count == 1) "story" else "stories" });
    }
};
