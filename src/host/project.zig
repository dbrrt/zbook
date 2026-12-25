//! The project zbook runs in: building its stories, and noticing when its files change.
const std = @import("std");

/// Where the build helper in build.zig installs the stories.
pub const stories_program = "zig-out/bin/zbook-stories";

/// The same stories as WebAssembly, from the step "zbook-wasm".
pub const wasm_program = "zig-out/bin/zbook-wasm.wasm";

pub const Result = union(enum) {
    built,
    /// What the compiler said, or why it could not run.
    failed: []u8,
};

/// Builds the stories of the project in the current directory. The caller frees a failure's text.
pub fn build(gpa: std.mem.Allocator, io: std.Io, step: []const u8) !Result {
    const result = std.process.run(gpa, io, .{ .argv = &.{ "zig", "build", step, "--error-style", "minimal", "--summary", "none" } }) catch |e| switch (e) {
        error.FileNotFound => return .{ .failed = try gpa.dupe(u8, "zig was not found. Install Zig 0.16 and make sure it is on your PATH.") },
        else => return e,
    };
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    if (result.term == .exited and result.term.exited == 0) return .built;
    return .{ .failed = try sourcePaths(gpa, result.stderr) };
}

/// The build helper compiles a copy of the sources in Zig's cache. This turns paths into that copy
/// back into paths in the project: "/x/.zig-cache/o/<hash>/src/a.zig" becomes "src/a.zig".
pub fn sourcePaths(gpa: std.mem.Allocator, messages: []const u8) ![]u8 {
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

/// Changes whenever a file in `dir` is added, removed, renamed, or written. Hidden directories and
/// what Zig and npm generate are left out.
pub fn fingerprint(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir) !u64 {
    var walker = try dir.walkSelectively(gpa);
    defer walker.deinit();
    // Added up, because directory order is not stable.
    var sum: u64 = 0;
    while (try walker.next(io)) |entry| {
        if (entry.basename[0] == '.') continue;
        if (entry.kind == .directory) {
            const generated = for ([_][]const u8{ "zig-out", "zig-pkg", "node_modules", "zbook-site" }) |name| {
                if (std.mem.eql(u8, entry.basename, name)) break true;
            } else false;
            // A directory can disappear between being listed and being opened.
            if (!generated) walker.enter(io, entry) catch |e| if (e == error.OutOfMemory) return e;
            continue;
        }
        const stat = entry.dir.statFile(io, entry.basename, .{}) catch continue;
        var hash: std.hash.Wyhash = .init(0);
        hash.update(entry.path);
        hash.update(std.mem.asBytes(&stat.mtime.nanoseconds));
        hash.update(std.mem.asBytes(&stat.size));
        hash.update(std.mem.asBytes(&stat.inode));
        sum +%= hash.final();
    }
    return sum;
}

const testing = std.testing;

test sourcePaths {
    const hash = "0123456789abcdef0123456789abcdef";
    const cases = [_][2][]const u8{
        .{ "/p/.zig-cache/o/" ++ hash ++ "/src/a.zig:1:2: error: x\n", "src/a.zig:1:2: error: x\n" },
        .{ "at .zig-cache/o/" ++ hash ++ "/src/a.zig and /p/.zig-cache/o/" ++ hash ++ "/b", "at src/a.zig and b" },
        .{ "see .zig-cache/o/short", "see .zig-cache/o/short" },
        .{ "nothing", "nothing" },
    };
    for (cases) |case| {
        const got = try sourcePaths(testing.allocator, case[0]);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(case[1], got);
    }
}

test "the fingerprint follows sources and ignores generated files" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = tmp.dir;
    try dir.createDirPath(io, "src/deep");
    try dir.writeFile(io, .{ .sub_path = "src/deep/a.zig", .data = "one" });
    const first = try fingerprint(testing.allocator, io, dir);
    try testing.expectEqual(first, try fingerprint(testing.allocator, io, dir));

    for ([_][]const u8{ ".zig-cache", "zig-out", "src/node_modules" }) |generated| {
        try dir.createDirPath(io, generated);
        var inside = try dir.openDir(io, generated, .{});
        defer inside.close(io);
        try inside.writeFile(io, .{ .sub_path = "x", .data = "x" });
    }
    try testing.expectEqual(first, try fingerprint(testing.allocator, io, dir));

    try dir.writeFile(io, .{ .sub_path = "src/deep/a.zig", .data = "three" });
    const edited = try fingerprint(testing.allocator, io, dir);
    try testing.expect(edited != first);
    try dir.writeFile(io, .{ .sub_path = "src/b.zig", .data = "" });
    try testing.expect(try fingerprint(testing.allocator, io, dir) != edited);
    try dir.deleteFile(io, "src/b.zig");
    try testing.expectEqual(edited, try fingerprint(testing.allocator, io, dir));
}
