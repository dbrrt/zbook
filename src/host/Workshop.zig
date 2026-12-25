//! The stories as they are right now. A new build replaces the old one only once it has answered, and
//! the old one goes away when the last request that uses it is done.
const std = @import("std");
const protocol = @import("zbook").protocol;
const Renderer = @import("Renderer.zig");
const docs = @import("docs.zig");
const Program = @import("project.zig").Program;
const Workshop = @This();

gpa: std.mem.Allocator,
io: std.Io,
/// A directory for zbook alone. It holds the programs in use, since the next build overwrites the
/// place they came from.
store: []const u8,
/// Leaves out what the stories write to standard error, except in reports of a problem.
quiet: bool = false,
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
    /// Its stories are in the order of the sidebar.
    index: protocol.Index = .{ .stories = &.{} },
    /// The file or directory that goes away with this build.
    made: []const u8 = "",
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
pub fn load(w: *Workshop, program: Program) !void {
    const new = try w.gpa.create(Build);
    new.* = .{ .state = .init(w.gpa), .renderer = .{ .io = w.io, .argv = &.{} } };
    var unused = true;
    defer if (unused) w.destroy(new);
    const arena = new.state.allocator();

    w.loads += 1;
    const cwd = std.Io.Dir.cwd();
    new.renderer.echo = new.renderer.echo and !w.quiet;
    switch (program) {
        .file => |path| {
            new.made = try std.fmt.allocPrint(arena, "{s}/stories-{d}", .{ w.store, w.loads });
            new.renderer.argv = try arena.dupe([]const u8, &.{new.made});
            try cwd.createDirPath(w.io, w.store);
            cwd.copyFile(path, cwd, new.made, w.io, .{}) catch return w.fail(Renderer.explain(error.CannotStart));
        },
        .bundle => |bundle| {
            defer w.gpa.free(bundle.directory);
            new.made = try arena.dupe(u8, bundle.directory);
            new.renderer.argv = try arena.dupe([]const u8, &.{ bundle.runtime, ".zbook/adapter/adapter.mjs", "serve", new.made });
        },
    }

    new.index = switch (try docs.load(arena, &new.renderer)) {
        .index => |index| index,
        .problem => |problem| return w.fail(problem),
    };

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
    if (b.made.len > 0) std.Io.Dir.cwd().deleteTree(w.io, b.made) catch {};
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

    try w.load(.{ .file = fixture });
    const first = try w.view(arena);
    try testing.expectEqual(null, first.problem);
    try testing.expect(first.revision != broken.revision);

    // Neither a program that is missing nor one that is no renderer gets to replace it.
    try tmp.dir.writeFile(io, .{ .sub_path = "junk", .data = "junk" });
    for ([_][]const u8{ "missing", "junk" }) |name| {
        try w.load(.{ .file = try std.fs.path.join(arena, &.{ store, name }) });
        const after = try w.view(arena);
        defer w.release(after);
        try testing.expectEqual(first.build, after.build);
        try testing.expect(after.problem != null);
    }

    // A request that began before the swap still finishes with the build it began with.
    try w.load(.{ .file = fixture });
    const second = try w.view(arena);
    try testing.expect(first.build != second.build);
    for ([_]View{ first, second }) |v|
        try testing.expect((try v.build.?.renderer.ask(arena, .{ .render = .{ .id = "misbehaving--fine" } })).answer == .rendered);
    const old = try arena.dupe(u8, first.build.?.renderer.argv[0]);
    w.release(first);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, old, .{}));
    w.release(second);
}
