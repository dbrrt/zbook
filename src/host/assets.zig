//! Serves files from the one directory a project names. Nothing outside it can be read, not even through
//! a link inside it.
const std = @import("std");

pub const File = struct { content_type: []const u8, body: []const u8 };

const max_size = 64 * 1024 * 1024;

/// `path` is the part of the URL after the prefix, still encoded. Null when there is no such file.
pub fn read(arena: std.mem.Allocator, io: std.Io, directory: []const u8, path: []const u8) error{OutOfMemory}!?File {
    const name = std.Uri.percentDecodeInPlace(try arena.dupe(u8, path));
    var parts = std.mem.splitScalar(u8, name, '/');
    // Also refuses hidden files, which are seldom meant to be public.
    while (parts.next()) |part| if (part.len == 0 or part[0] == '.') return null;
    if (std.mem.indexOfAny(u8, name, "\\\x00") != null) return null;

    const cwd = std.Io.Dir.cwd();
    const root = cwd.realPathFileAlloc(io, directory, arena) catch |e| return missing(e);
    const file = cwd.realPathFileAlloc(io, try std.fs.path.join(arena, &.{ root, name }), arena) catch |e| return missing(e);
    const inside = std.mem.cutPrefix(u8, file, root) orelse return null;
    if (inside.len == 0 or inside[0] != '/') return null;
    const stat = cwd.statFile(io, file, .{}) catch return null;
    // Reading a pipe would wait forever.
    if (stat.kind != .file) return null;
    const body = cwd.readFileAlloc(io, file, arena, .limited(max_size)) catch |e| return missing(e);
    return .{ .content_type = contentType(name), .body = body };
}

fn missing(e: anyerror) error{OutOfMemory}!?File {
    return if (e == error.OutOfMemory) error.OutOfMemory else null;
}

fn contentType(name: []const u8) []const u8 {
    const types = [_][2][]const u8{
        .{ ".css", "text/css; charset=utf-8" },        .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".mjs", "text/javascript; charset=utf-8" }, .{ ".json", "application/json" },
        .{ ".html", "text/html; charset=utf-8" },      .{ ".txt", "text/plain; charset=utf-8" },
        .{ ".svg", "image/svg+xml" },                  .{ ".png", "image/png" },
        .{ ".jpg", "image/jpeg" },                     .{ ".jpeg", "image/jpeg" },
        .{ ".gif", "image/gif" },                      .{ ".webp", "image/webp" },
        .{ ".avif", "image/avif" },                    .{ ".ico", "image/x-icon" },
        .{ ".woff", "font/woff" },                     .{ ".woff2", "font/woff2" },
        .{ ".ttf", "font/ttf" },                       .{ ".otf", "font/otf" },
        .{ ".mp4", "video/mp4" },                      .{ ".webm", "video/webm" },
        .{ ".mp3", "audio/mpeg" },                     .{ ".wasm", "application/wasm" },
    };
    for (types) |t| if (std.ascii.endsWithIgnoreCase(name, t[0])) return t[1];
    return "application/octet-stream";
}

const testing = std.testing;

test "only files inside the directory can be read" {
    const io = testing.io;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "public/fonts");
    try tmp.dir.createDirPath(io, "public-not");
    for ([_][]const u8{ "secret.txt", "public-not/x.txt", "public/app.css", "public/fonts/a b.woff2", "public/.env" }) |name|
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = name });
    try tmp.dir.symLink(io, "../secret.txt", "public/link.txt", .{});
    try tmp.dir.symLink(io, "../public-not", "public/linked", .{});
    try tmp.dir.symLink(io, "app.css", "public/same.css", .{});
    const root = try tmp.dir.realPathFileAlloc(io, "public", arena);

    const css = (try read(arena, io, root, "app.css")).?;
    try testing.expectEqualStrings("public/app.css", css.body);
    try testing.expectEqualStrings("text/css; charset=utf-8", css.content_type);
    try testing.expectEqualStrings("font/woff2", (try read(arena, io, root, "fonts/a%20b.woff2")).?.content_type);
    try testing.expect(try read(arena, io, root, "same.css") != null);
    for ([_][]const u8{
        "",                    "/",               "..",            "../secret.txt", "%2e%2e/secret.txt", "..%2fsecret.txt", "fonts/../../secret.txt",
        "fonts",               "//etc/passwd",    "%2Fetc/passwd", ".env",          "%2eenv",            "link.txt",        "linked/x.txt",
        "../public-not/x.txt", "..%5csecret.txt", "app.css%00",    "app.css/",      "nope.css",
    }) |path| try testing.expectEqual(null, try read(arena, io, root, path));
    try testing.expectEqual(null, try read(arena, io, "/nonexistent", "app.css"));
}
