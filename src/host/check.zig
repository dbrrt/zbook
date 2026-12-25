//! `zbook test`: compares the HTML of each story with a stored copy.
const std = @import("std");
const site = @import("site");
const diff = @import("diff.zig");
const docs = @import("docs.zig");
const Renderer = @import("Renderer.zig");

pub const Options = struct {
    /// Where the stored copies are, one file for each story.
    snapshots: []const u8 = "snapshots",
    /// Stores what the stories look like now, instead of comparing.
    update: bool = false,
    /// Only stories whose id has one of these in it. All, when empty.
    only: []const []const u8 = &.{},
};

pub const Result = struct {
    /// The id of a story.
    story: []const u8,
    state: enum { passed, updated, failed },
    message: []const u8 = "",
};

pub const Report = union(enum) {
    results: []const Result,
    /// Nothing could be tested.
    problem: []const u8,
};

/// The report lives in `arena`.
pub fn run(arena: std.mem.Allocator, io: std.Io, renderer: *Renderer, options: Options) !Report {
    const index = switch (try docs.load(arena, renderer)) {
        .index => |index| index,
        .problem => |problem| return .{ .problem = problem },
    };
    const cwd = std.Io.Dir.cwd();
    if (options.update) try cwd.createDirPath(io, options.snapshots);
    var stored: ?std.Io.Dir = cwd.openDir(io, options.snapshots, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => null,
        else => return .{ .problem = try std.fmt.allocPrint(arena, "The directory \"{s}\" cannot be opened: {t}", .{ options.snapshots, e }) },
    };
    defer if (stored) |*dir| dir.close(io);

    var results: std.ArrayList(Result) = .empty;
    for (index.stories) |s| if (isChosen(options.only, s.id)) {
        const html = switch (try renderer.ask(arena, .{ .render = .{ .id = s.id } })) {
            .answer => |answer| switch (answer) {
                .rendered => |rendered| rendered.html,
                .failure => |f| {
                    try results.append(arena, .{ .story = s.id, .state = .failed, .message = f.message });
                    continue;
                },
                else => {
                    try results.append(arena, .{ .story = s.id, .state = .failed, .message = Renderer.explain(error.BadAnswer) });
                    continue;
                },
            },
            .problem => |p| {
                try results.append(arena, .{ .story = s.id, .state = .failed, .message = try std.fmt.allocPrint(arena, "{s}\n{s}", .{ Renderer.explain(p.cause), p.output }) });
                continue;
            },
        };
        try results.append(arena, try compare(arena, io, stored, s.id, html, options.update));
    };
    if (results.items.len == 0) return .{ .problem = "No story matches." };
    // With a filter, the other copies are not in question.
    if (stored) |dir| if (options.only.len == 0) {
        var gone: std.ArrayList(Result) = .empty;
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| {
            const id = std.mem.cutSuffix(u8, entry.name, ".html") orelse continue;
            // Others are not zbook's.
            if (std.mem.indexOf(u8, id, "--") == null or site.find(index.stories, id) != null) continue;
            try gone.append(arena, .{
                .story = try arena.dupe(u8, id),
                .state = if (options.update) .updated else .failed,
                .message = if (options.update) "Removed the stored copy: the story is gone." else "There is a stored copy, but no such story. To remove the copy, run zbook test --update",
            });
        }
        // Afterwards, because deleting while listing can skip entries.
        if (options.update) for (gone.items) |g| try dir.deleteFile(io, try std.fmt.allocPrint(arena, "{s}.html", .{g.story}));
        std.mem.sort(Result, gone.items, {}, struct {
            fn less(_: void, a: Result, b: Result) bool {
                return std.mem.lessThan(u8, a.story, b.story);
            }
        }.less);
        try results.appendSlice(arena, gone.items);
    };
    return .{ .results = results.items };
}

fn compare(arena: std.mem.Allocator, io: std.Io, stored: ?std.Io.Dir, id: []const u8, html: []const u8, update: bool) !Result {
    const now = try std.fmt.allocPrint(arena, "{s}\n", .{try site.format.exact(arena, html)});
    const name = try std.fmt.allocPrint(arena, "{s}.html", .{id});
    const before: ?[]const u8 = if (stored) |dir| dir.readFileAlloc(io, name, arena, .unlimited) catch |e| switch (e) {
        error.FileNotFound => null,
        else => return e,
    } else null;
    if (before) |text| if (std.mem.eql(u8, text, now)) return .{ .story = id, .state = .passed };
    if (update) {
        try stored.?.writeFile(io, .{ .sub_path = name, .data = now });
        return .{ .story = id, .state = .updated, .message = if (before == null) "Stored a first copy." else "Stored a new copy." };
    }
    return .{ .story = id, .state = .failed, .message = if (before) |text| try diff.lines(arena, text, now) else "There is no stored copy yet. To store one, run zbook test --update" };
}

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
    var renderer: Renderer = .{ .io = io, .argv = &.{@import("test_options").renderer_fixture} };
    defer renderer.deinit();
    const fine: Options = .{ .snapshots = place, .only = &.{"misbehaving--fine"} };
    var updating = fine;
    updating.update = true;

    try testing.expectEqual(.failed, (try run(arena, io, &renderer, fine)).results[0].state);
    try testing.expectEqual(.updated, (try run(arena, io, &renderer, updating)).results[0].state);
    try testing.expectEqual(.passed, (try run(arena, io, &renderer, fine)).results[0].state);
    // An update leaves alone what has not changed.
    try testing.expectEqual(.passed, (try run(arena, io, &renderer, updating)).results[0].state);

    var copies = try tmp.dir.openDir(io, "copies", .{});
    defer copies.close(io);
    try copies.writeFile(io, .{ .sub_path = "misbehaving--fine.html", .data = "<p>before</p>\n" });
    const changed = (try run(arena, io, &renderer, fine)).results[0];
    try testing.expectEqual(.failed, changed.state);
    try testing.expect(std.mem.startsWith(u8, changed.message, "- <p>before</p>\n+ "));

    try testing.expectEqualStrings("No story matches.", (try run(arena, io, &renderer, .{ .only = &.{"nowhere"} })).problem);
}
