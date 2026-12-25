//! The stories as they are right now. A new build replaces the old one only once it has answered, and
//! the old one goes away when the last request that uses it is done.
const std = @import("std");
const protocol = @import("zbook").protocol;
const Renderer = @import("Renderer.zig");
const manager = @import("manager.zig");
const Workshop = @This();

gpa: std.mem.Allocator,
io: std.Io,
/// A directory for zbook alone. It holds the programs in use, since the next build overwrites the
/// place they came from.
store: []const u8,
mutex: std.Io.Mutex = .init,
current: ?*Build = null,
/// Why the newest sources are not what is being shown.
problem: ?[]const u8 = null,
/// Goes up whenever `current` or `problem` changes.
revision: u32 = 0,
loads: u32 = 0,

pub const Build = struct {
    state: std.heap.ArenaAllocator,
    renderer: Renderer,
    /// In the order of `manager.lessThan`.
    stories: []const protocol.StoryInfo = &.{},
    globals: []const protocol.Global = &.{},
    head: []const u8 = "",
    assets: ?[]const u8 = null,
    users: u32 = 1,
};

/// What one request works with. Give it back with `release`.
pub const View = struct { build: ?*Build, problem: ?[]const u8, revision: u32 };

pub fn deinit(w: *Workshop) void {
    if (w.current) |b| w.drop(b);
    if (w.problem) |p| w.gpa.free(p);
}

pub fn view(w: *Workshop, arena: std.mem.Allocator) error{OutOfMemory}!View {
    w.mutex.lockUncancelable(w.io);
    defer w.mutex.unlock(w.io);
    const problem = if (w.problem) |p| try arena.dupe(u8, p) else null;
    if (w.current) |b| b.users += 1;
    return .{ .build = w.current, .problem = problem, .revision = w.revision };
}

pub fn release(w: *Workshop, v: View) void {
    if (v.build) |b| w.drop(b);
}

/// Keeps showing the last good build and remembers why there is no newer one.
pub fn fail(w: *Workshop, problem: []const u8) error{OutOfMemory}!void {
    const copy = try w.gpa.dupe(u8, problem);
    w.mutex.lockUncancelable(w.io);
    defer w.mutex.unlock(w.io);
    if (w.problem) |old| w.gpa.free(old);
    w.problem = copy;
    w.revision += 1;
}

/// Starts `program` and switches to it. If it does not work, this is the same as `fail`.
pub fn load(w: *Workshop, program: []const u8) !void {
    const new = try w.gpa.create(Build);
    new.* = .{ .state = .init(w.gpa), .renderer = undefined };
    var unused = true;
    defer if (unused) w.destroy(new);
    const arena = new.state.allocator();

    w.loads += 1;
    const cwd = std.Io.Dir.cwd();
    const copy = try std.fmt.allocPrint(arena, "{s}/stories-{d}", .{ w.store, w.loads });
    new.renderer = .{ .io = w.io, .argv = try arena.dupe([]const u8, &.{copy}) };
    try cwd.createDirPath(w.io, w.store);
    cwd.copyFile(program, cwd, copy, w.io, .{}) catch return w.fail(Renderer.explain(error.CannotStart));

    const listed = switch (try new.renderer.ask(arena, .{ .list = .{} })) {
        .answer => |answer| switch (answer) {
            .index => |index| index,
            .failure => |f| return w.fail(f.message),
            else => return w.fail(Renderer.explain(error.BadAnswer)),
        },
        .problem => |p| return w.fail(try std.fmt.allocPrint(arena, "{s}\n{s}", .{ Renderer.explain(p.cause), p.output })),
    };
    const stories = try arena.dupe(protocol.StoryInfo, listed.stories);
    std.mem.sort(protocol.StoryInfo, stories, {}, manager.lessThan);
    new.stories = stories;
    new.globals = listed.globals;
    new.head = listed.head;
    new.assets = listed.assets;

    unused = false;
    w.mutex.lockUncancelable(w.io);
    const old = w.current;
    w.current = new;
    if (w.problem) |p| w.gpa.free(p);
    w.problem = null;
    w.revision += 1;
    w.mutex.unlock(w.io);
    if (old) |b| w.drop(b);
}

fn drop(w: *Workshop, b: *Build) void {
    w.mutex.lockUncancelable(w.io);
    b.users -= 1;
    const last = b.users == 0;
    w.mutex.unlock(w.io);
    if (last) w.destroy(b);
}

fn destroy(w: *Workshop, b: *Build) void {
    b.renderer.deinit();
    std.Io.Dir.cwd().deleteFile(w.io, b.renderer.argv[0]) catch {};
    b.state.deinit();
    w.gpa.destroy(b);
}

const testing = std.testing;
const fixture = @import("test_options").renderer_fixture;

test "a new build replaces the old one, and a bad one does not" {
    const io = testing.io;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const store = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var w: Workshop = .{ .gpa = testing.allocator, .io = io, .store = store };
    defer w.deinit();

    try w.fail("src/a.zig:1:1: error: no");
    const broken = try w.view(arena);
    defer w.release(broken);
    try testing.expectEqual(null, broken.build);
    try testing.expectEqualStrings("src/a.zig:1:1: error: no", broken.problem.?);

    try w.load(fixture);
    const first = try w.view(arena);
    try testing.expectEqual(null, first.problem);
    try testing.expect(first.revision != broken.revision);

    // Neither a program that is missing nor one that is no renderer gets to replace it.
    try tmp.dir.writeFile(io, .{ .sub_path = "junk", .data = "junk" });
    for ([_][]const u8{ "missing", "junk" }) |name| {
        try w.load(try std.fs.path.join(arena, &.{ store, name }));
        const after = try w.view(arena);
        defer w.release(after);
        try testing.expectEqual(first.build, after.build);
        try testing.expect(after.problem != null);
    }

    // A request that began before the swap still finishes with the build it began with.
    try w.load(fixture);
    const second = try w.view(arena);
    try testing.expect(first.build != second.build);
    for ([_]View{ first, second }) |v|
        try testing.expect((try v.build.?.renderer.ask(arena, .{ .render = .{ .id = "misbehaving--fine" } })).answer == .rendered);
    const old = try arena.dupe(u8, first.build.?.renderer.argv[0]);
    w.release(first);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, old, .{}));
    w.release(second);
}
