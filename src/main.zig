const std = @import("std");
const zbook = @import("zbook");
const Renderer = @import("host/Renderer.zig");
const manager = @import("host/manager.zig");
const server = @import("host/server.zig");
const scaffold = @import("scaffold.zig");

const usage =
    \\Usage: zbook <command>
    \\
    \\  init [directory]   Add zbook and a first story to a project
    \\      --zbook <path>   Use a local copy of zbook instead of downloading it
    \\  dev                Build the stories in this project and show them in the browser
    \\      --port <number>  Default: 6006
    \\  help               Show this text
    \\
;

/// Where the build helper in build.zig installs the stories.
const stories_program = "zig-out/bin/zbook-stories";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const command = if (args.len > 1) args[1] else "help";
    const rest = args[@min(2, args.len)..];
    if (std.mem.eql(u8, command, "dev")) return dev(init, rest);
    if (std.mem.eql(u8, command, "init")) return start(init, rest);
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
    const arena = init.arena.allocator();
    try build(init);

    var renderer: Renderer = .{ .io = init.io, .argv = &.{stories_program} };
    defer renderer.deinit();
    const answer = renderer.ask(arena, .{ .list = .{} }) catch |e| fail("{s}", .{Renderer.explain(e)});
    if (answer != .stories) fail("{s}", .{Renderer.explain(error.BadAnswer)});
    const stories = try arena.dupe(zbook.protocol.StoryInfo, answer.stories);
    std.mem.sort(zbook.protocol.StoryInfo, stories, {}, manager.lessThan);
    server.run(init.gpa, init.io, .{ .renderer = &renderer, .stories = stories }, port) catch |e| switch (e) {
        error.AddressInUse => fail("Port {d} is in use. Choose another with --port.", .{port}),
        else => return e,
    };
}

fn build(init: std.process.Init) !void {
    std.debug.print("Building the stories...\n", .{});
    const result = std.process.run(init.gpa, init.io, .{ .argv = &.{ "zig", "build", "zbook-stories" } }) catch |e| switch (e) {
        error.FileNotFound => fail("zig was not found. Install Zig 0.16 and make sure it is on your PATH.", .{}),
        else => return e,
    };
    defer init.gpa.free(result.stdout);
    defer init.gpa.free(result.stderr);
    const messages = try sourcePaths(init.gpa, result.stderr);
    defer init.gpa.free(messages);
    if (result.term == .exited and result.term.exited == 0) return;
    fail("{s}\nThe stories did not build.", .{messages});
}

/// The build helper compiles a copy of the sources in Zig's cache. This turns paths into that copy
/// back into paths in the project: "/x/.zig-cache/o/<hash>/src/a.zig" becomes "src/a.zig".
fn sourcePaths(gpa: std.mem.Allocator, messages: []const u8) ![]u8 {
    const marker = "zig-cache/o/";
    const hash_len = 32;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rest = messages;
    while (std.mem.indexOf(u8, rest, marker)) |at| {
        const end = at + marker.len + hash_len;
        const start_of_path = if (std.mem.lastIndexOfAny(u8, rest[0..at], " \n\t('\"=")) |i| i + 1 else 0;
        const is_copy = end < rest.len and rest[end] == '/' and for (rest[end - hash_len .. end]) |c| {
            if (!std.ascii.isHex(c)) break false;
        } else true;
        const keep = if (is_copy) start_of_path else at + marker.len;
        try out.appendSlice(gpa, rest[0..keep]);
        rest = rest[if (is_copy) end + 1 else at + marker.len..];
    }
    try out.appendSlice(gpa, rest);
    return out.toOwnedSlice(gpa);
}

test sourcePaths {
    const hash = "0123456789abcdef0123456789abcdef";
    const cases = [_][2][]const u8{
        .{ "/p/.zig-cache/o/" ++ hash ++ "/src/a.zig:1:2: error: x\n", "src/a.zig:1:2: error: x\n" },
        .{ "at .zig-cache/o/" ++ hash ++ "/src/a.zig and /p/.zig-cache/o/" ++ hash ++ "/b", "at src/a.zig and b" },
        .{ "see .zig-cache/o/short", "see .zig-cache/o/short" },
        .{ "nothing", "nothing" },
    };
    for (cases) |case| {
        const got = try sourcePaths(std.testing.allocator, case[0]);
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(case[1], got);
    }
}
