//! The project zbook runs in: building its stories, and noticing when its files change.
const std = @import("std");

/// Where the build helper in build.zig installs the stories.
const stories_program = "zig-out/bin/zbook-stories";

/// The same stories as WebAssembly, from the step "zbook-wasm".
pub const wasm_program = "zig-out/bin/zbook-wasm.wasm";

/// The settings of a project whose stories are written in JavaScript. Without it, a project is written in Zig.
const settings_file = "zbook.json";

const adapter = [_][2][]const u8{
    .{ "adapter.mjs", @embedFile("../js/adapter.mjs") },
    .{ "csf.js", @embedFile("../js/csf.js") },
    .{ "migrate.js", @embedFile("../js/migrate.js") },
    .{ "client.js", @embedFile("../js/client.js") },
    .{ "html.server.js", @embedFile("../js/html.server.js") },
    .{ "html.client.js", @embedFile("../js/html.client.js") },
    .{ "react.js", @embedFile("../js/react.js") },
    .{ "react.server.js", @embedFile("../js/react.server.js") },
    .{ "react.client.js", @embedFile("../js/react.client.js") },
    .{ "vue.js", @embedFile("../js/vue.js") },
    .{ "vue.server.js", @embedFile("../js/vue.server.js") },
    .{ "vue.client.js", @embedFile("../js/vue.client.js") },
    .{ "svelte.js", @embedFile("../js/svelte.js") },
    .{ "svelte.server.js", @embedFile("../js/svelte.server.js") },
    .{ "svelte.client.js", @embedFile("../js/svelte.client.js") },
    .{ "Layers.svelte", @embedFile("../js/Layers.svelte") },
};

/// The project in the current directory.
pub const Project = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    language: union(enum) {
        zig,
        /// The program that runs the stories.
        javascript: enum { node, bun },
    },

    pub const Mode = enum { development, production };

    pub const Result = union(enum) {
        built: Program,
        /// What the compiler said, or why it could not run.
        failed: []u8,
    };

    pub fn open(gpa: std.mem.Allocator, io: std.Io) !Project {
        const cwd = std.Io.Dir.cwd();
        var p: Project = .{ .gpa = gpa, .io = io, .language = .zig };
        const text = cwd.readFileAlloc(io, settings_file, gpa, .limited(1024 * 1024)) catch |e| return if (e == error.FileNotFound) p else e;
        defer gpa.free(text);
        // The adapter explains what is wrong with a file that cannot be read.
        const asked = std.json.parseFromSlice(struct { runtime: ?enum { node, bun } = null }, gpa, text, .{ .ignore_unknown_fields = true }) catch null;
        defer if (asked) |a| a.deinit();
        const uses_bun = for ([_][]const u8{ "bun.lock", "bun.lockb" }) |name| {
            cwd.access(io, name, .{}) catch continue;
            break true;
        } else false;
        p.language = .{ .javascript = if (uses_bun) .bun else .node };
        if (asked) |a| if (a.value.runtime) |runtime| {
            p.language.javascript = if (runtime == .bun) .bun else .node;
        };
        return p;
    }

    /// A directory that zbook may fill, and that belongs in no repository.
    pub fn home(p: Project) []const u8 {
        return if (p.language == .zig) ".zig-cache/zbook" else ".zbook";
    }

    /// Builds the stories. What it needs is put into `store`. The caller frees a failure's text.
    pub fn build(p: Project, store: []const u8, mode: Mode) !Result {
        return p.buildWith(store, mode, false);
    }

    /// Like `build`. When `hot` is set and the runtime is Bun, the client is bundled on each request.
    pub fn buildWith(p: Project, store: []const u8, mode: Mode, hot: bool) !Result {
        const runtime = switch (p.language) {
            .zig => return if (try p.buildStep("zbook-stories")) |text| .{ .failed = text } else .{ .built = .{ .file = stories_program } },
            .javascript => |runtime| @tagName(runtime),
        };
        const cwd = std.Io.Dir.cwd();
        try p.installAdapter();
        var token: [6]u8 = undefined;
        p.io.random(&token);
        const directory = try std.fmt.allocPrint(p.gpa, "{s}/build-{x}", .{ store, token });
        errdefer p.gpa.free(directory);
        const result = std.process.run(p.gpa, p.io, .{ .argv = &.{ runtime, ".zbook/adapter/adapter.mjs", "build", directory, @tagName(mode), if (hot) "hot" else "" } }) catch |e| switch (e) {
            error.FileNotFound => {
                p.gpa.free(directory);
                return .{ .failed = try std.fmt.allocPrint(p.gpa, "{s} was not found. Install it, or set \"runtime\" in zbook.json to the other one of node and bun.", .{runtime}) };
            },
            else => return e,
        };
        defer p.gpa.free(result.stdout);
        if (result.term == .exited and result.term.exited == 0) {
            p.gpa.free(result.stderr);
            return .{ .built = .{ .bundle = .{ .runtime = runtime, .directory = directory } } };
        }
        cwd.deleteTree(p.io, directory) catch {};
        p.gpa.free(directory);
        return .{ .failed = result.stderr };
    }

    fn installAdapter(p: Project) !void {
        try std.Io.Dir.cwd().createDirPath(p.io, ".zbook/adapter");
        // The first keeps this directory out of repositories, the second says how to read the adapter.
        try p.keep(".zbook/.gitignore", "*\n");
        try p.keep(".zbook/package.json", "{\"type\":\"module\"}\n");
        inline for (adapter) |file| try p.keep(".zbook/adapter/" ++ file[0], file[1]);
    }

    /// Writes zbook.json for a Storybook project. What it has to say goes to the terminal.
    pub fn migrate(gpa: std.mem.Allocator, io: std.Io) !bool {
        const p: Project = .{ .gpa = gpa, .io = io, .language = .zig };
        try p.installAdapter();
        for ([_][]const u8{ "node", "bun" }) |runtime| {
            var child = std.process.spawn(io, .{ .argv = &.{ runtime, ".zbook/adapter/adapter.mjs", "migrate" } }) catch |e| if (e == error.FileNotFound) continue else return e;
            const term = try child.wait(io);
            return term == .exited and term.exited == 0;
        }
        return error.NoRuntime;
    }

    /// Two copies of zbook may do this at the same time.
    fn keep(p: Project, path: []const u8, text: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        if (cwd.readFileAlloc(p.io, path, p.gpa, .limited(1024 * 1024))) |old| {
            defer p.gpa.free(old);
            if (std.mem.eql(u8, old, text)) return;
        } else |e| if (e == error.OutOfMemory) return e;
        var token: [6]u8 = undefined;
        p.io.random(&token);
        const fresh = try std.fmt.allocPrint(p.gpa, "{s}.{x}", .{ path, token });
        defer p.gpa.free(fresh);
        try cwd.writeFile(p.io, .{ .sub_path = fresh, .data = text });
        try cwd.rename(fresh, cwd, path, p.io);
    }

    /// Runs a step of build.zig. Returns what the compiler said if it failed, for the caller to free.
    pub fn buildStep(p: Project, step: []const u8) !?[]u8 {
        const result = std.process.run(p.gpa, p.io, .{ .argv = &.{ "zig", "build", step, "--error-style", "minimal", "--summary", "none" } }) catch |e| switch (e) {
            error.FileNotFound => return try p.gpa.dupe(u8, "zig was not found. Install Zig 0.16 and make sure it is on your PATH."),
            else => return e,
        };
        defer p.gpa.free(result.stdout);
        defer p.gpa.free(result.stderr);
        if (result.term == .exited and result.term.exited == 0) return null;
        return try sourcePaths(p.gpa, result.stderr);
    }
};

/// Something that answers for stories.
pub const Program = union(enum) {
    /// The next build overwrites it, so whoever uses it makes a copy.
    file: []const u8,
    /// A directory for the adapter, made for this build alone. Whoever uses it frees the name.
    bundle: struct { runtime: []const u8, directory: []const u8 },
};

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
        // Many projects keep the settings of their stories in this one.
        if (entry.basename[0] == '.' and !std.mem.eql(u8, entry.basename, ".storybook")) continue;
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
