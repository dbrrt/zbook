//! `zbook build`: writes the site as files that any static host can serve, at any address.
const std = @import("std");
const zbook = @import("zbook");
const site = @import("site");
const assets = @import("assets.zig");
const project = @import("project.zig");
const server = @import("server.zig");
const Workshop = @import("Workshop.zig");

pub const Options = struct {
    /// Replaced as a whole.
    out: []const u8,
    /// Whether to add the WebAssembly that makes controls and search work.
    interactive: bool,
};

/// Marks a directory as one that this may delete.
const mark = ".zbook-site";

pub const Error = error{ NotOurs, Failed };

/// Returns the number of stories. Says on standard error what went wrong before it returns `Failed`.
pub fn run(gpa: std.mem.Allocator, io: std.Io, workshop: *Workshop, options: Options) !usize {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    const cwd = std.Io.Dir.cwd();

    const now = try workshop.view(arena);
    defer workshop.release(now);
    if (now.problem) |p| return complain("{s}", .{p});
    const listed = now.build.?.index;

    if (cwd.openDir(io, options.out, .{ .iterate = true })) |opened| {
        var dir = opened;
        defer dir.close(io);
        var entries = dir.iterate();
        const empty = try entries.next(io) == null;
        if (!empty) dir.access(io, mark, .{}) catch return error.NotOurs;
    } else |e| if (e != error.FileNotFound) return e;
    try cwd.deleteTree(io, options.out);
    try cwd.createDirPath(io, options.out);
    var out = try cwd.openDir(io, options.out, .{});
    defer out.close(io);
    try write(io, out, mark, "");

    // Pages come later, so that they win over a file with the same name.
    for ([_]?[]const u8{ listed.public, listed.assets, listed.bundles }, [_][]const u8{ "", "assets/", "_client/" }) |from_directory, to| if (from_directory) |directory| {
        var from = cwd.openDir(io, directory, .{ .iterate = true }) catch return complain("The directory of the assets, \"{s}\", cannot be opened.", .{directory});
        defer from.close(io);
        var walker = try from.walk(arena);
        while (try walker.next(io)) |entry| {
            var name: std.Io.Writer.Allocating = .init(arena);
            try std.Uri.Component.percentEncode(&name.writer, entry.path, isPlain);
            const file = try assets.read(arena, io, directory, name.written()) orelse continue;
            try write(io, out, try std.fmt.allocPrint(arena, "{s}{s}", .{ to, entry.path }), file.body);
        }
    };

    var links: site.Variants = .{ .arena = arena };
    var failures: usize = 0;
    var writer: Pages = .{ .arena = arena, .io = io, .out = out, .index = listed, .renderer = server.rendererOf(&now.build.?.renderer), .variants = &links, .interactive = options.interactive, .failures = &failures };
    inline for (site.files) |file| try write(io, out, "_zbook/" ++ file[0], site.embedded(file[0]));
    try writer.page("/search", "", "search");
    try writer.page("/components", "", "components");
    for (listed.stories) |s| {
        inline for (.{ "story", "preview", "html" }) |kind| {
            const path = try std.fmt.allocPrint(arena, "/" ++ kind ++ "/{s}", .{s.id});
            try writer.page(path, "", path[1..]);
        }
        if (options.interactive) {
            const path = try std.fmt.allocPrint(arena, "/grid/{s}", .{s.id});
            try writer.page(path, "", path[1..]);
        }
        const component = try std.fmt.allocPrint(arena, "/docs/{s}", .{site.manager.componentOf(s)});
        try writer.page(component, "", component[1..]);
    }
    for (listed.pages) |p| {
        const path = try std.fmt.allocPrint(arena, "/page/{s}", .{try site.manager.pageName(arena, p.path)});
        try writer.page(path, "", path[1..]);
    }
    // Stories in texts can have arguments of their own. Writing one can bring up more.
    var done: usize = 0;
    while (done < links.list.items.len) : (done += 1) {
        const v = links.list.items[done];
        try writer.page(v.path, v.query, v.place);
    }
    const home = try site.respond(arena, writer.now(""), "/", "");
    try writer.page(if (home.location) |to| std.mem.trimEnd(u8, to[1..], "/") else "/", "", "");

    if (options.interactive) {
        const wasm = try cwd.readFileAlloc(io, project.wasm_program, arena, .unlimited);
        const book = try std.json.Stringify.valueAlloc(arena, listed, .{});
        // Named after their content, so that a cached worker never meets files of another build.
        const wasm_name = try std.fmt.allocPrint(arena, "_zbook/stories-{x}.wasm", .{std.hash.Wyhash.hash(0, wasm)});
        const book_name = try std.fmt.allocPrint(arena, "_zbook/book-{x}.json", .{std.hash.Wyhash.hash(0, book)});
        try write(io, out, wasm_name, wasm);
        try write(io, out, book_name, book);
        const named = try std.mem.replaceOwned(u8, arena, site.embedded("worker.js"), "@WASM@", wasm_name);
        try write(io, out, "worker.js", try std.mem.replaceOwned(u8, arena, named, "@BOOK@", book_name));
    }
    if (failures > 0) return complain("{d} {s} did not render.", .{ failures, if (failures == 1) "story" else "stories" });
    return listed.stories.len;
}

const Pages = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    out: std.Io.Dir,
    index: zbook.protocol.Index,
    renderer: site.Renderer,
    variants: *site.Variants,
    interactive: bool,
    failures: *usize,

    fn now(p: Pages, place: []const u8) site.Now {
        var links: site.Links = .below(place);
        links.variants = p.variants;
        links.interactive = p.interactive;
        return .{ .book = p.index, .revision = "", .renderer = p.renderer, .links = links };
    }

    fn page(p: Pages, path: []const u8, query: []const u8, place: []const u8) !void {
        const reply = try site.respond(p.arena, p.now(place), path, query);
        if (reply.status == 500 and std.mem.startsWith(u8, path, "/preview/")) {
            p.failures.* += 1;
            std.debug.print("{s} did not render.\n", .{path["/preview/".len..]});
        }
        try write(p.io, p.out, if (place.len == 0) "index.html" else try std.fmt.allocPrint(p.arena, "{s}/index.html", .{place}), reply.body);
    }
};

fn complain(comptime fmt: []const u8, args: anytype) Error {
    std.debug.print(fmt ++ "\n", args);
    return error.Failed;
}

fn write(io: std.Io, dir: std.Io.Dir, path: []const u8, bytes: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(io, parent);
    try dir.writeFile(io, .{ .sub_path = path, .data = bytes });
}

fn isPlain(c: u8) bool {
    return c != '%';
}
