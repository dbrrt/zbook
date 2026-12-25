//! `zbook init`: a project with one component and its stories.
const std = @import("std");

const build_zig = @embedFile("template/build.zig.txt");
const button_zig = @embedFile("template/button.zig.txt");
const button_stories_zig = @embedFile("template/button.stories.zig.txt");
const source = "git+https://github.com/dbrrt/zbook.git";

pub const existing_project_help =
    \\This directory already has a build.zig, so nothing was changed. To add zbook yourself:
    \\
    \\  1. Run: zig fetch --save=zbook 
++ source ++
    \\
    \\  2. In build.zig, add at the top:
    \\       const zbook = @import("zbook");
    \\     and inside build():
    \\       zbook.addStories(b, .{ .dir = "src", .target = target, .optimize = optimize });
    \\  3. Add a file that ends in .stories.zig, then run: zbook dev
;

/// Writes the files, and refuses to touch a directory that has a build.zig. `local` is the path of a
/// copy of zbook to depend on; without it the published package is fetched.
pub fn create(init: std.process.Init, directory: []const u8, local: ?[]const u8) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, directory);
    var dir = try cwd.openDir(io, directory, .{});
    defer dir.close(io);
    for ([_][]const u8{ "build.zig", "build.zig.zon" }) |name| {
        if (dir.access(io, name, .{})) return error.AlreadyAProject else |e| if (e != error.FileNotFound) return e;
    }

    var id: [4]u8 = undefined;
    io.random(&id);
    const dependency = if (local) |path| try std.fmt.allocPrint(arena, "\n        .zbook = .{{ .path = \"{f}\" }},\n    ", .{
        std.zig.fmtString(try relative(arena, io, dir, path)),
    }) else "";
    const manifest = try std.fmt.allocPrint(arena,
        \\.{{
        \\    .name = .stories,
        \\    .version = "0.0.0",
        \\    .fingerprint = 0x{x},
        \\    .minimum_zig_version = "0.16.0",
        \\    .dependencies = .{{{s}}},
        \\    .paths = .{{ "build.zig", "build.zig.zon", "src" }},
        \\}}
        \\
    , .{ fingerprint("stories", std.mem.readInt(u32, &id, .little)), dependency });

    try dir.createDirPath(io, "src");
    const files = [_][2][]const u8{
        .{ "build.zig.zon", manifest },
        .{ "build.zig", build_zig },
        .{ "src/button.zig", button_zig },
        .{ "src/button.stories.zig", button_stories_zig },
    };
    for (files) |f| dir.writeFile(io, .{ .sub_path = f[0], .data = f[1], .flags = .{ .exclusive = true } }) catch |e| switch (e) {
        error.PathAlreadyExists => {},
        else => return e,
    };
    if (local != null) return;
    var child = try std.process.spawn(io, .{ .argv = &.{ "zig", "fetch", "--save=zbook", source }, .cwd = .{ .dir = dir } });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) {
        // Leave nothing half made, so that the command can be run again.
        for ([_][]const u8{ "build.zig", "build.zig.zon" }) |name| try dir.deleteFile(io, name);
        return error.FetchFailed;
    }
}

/// Zig requires the upper half to be a checksum of the package name.
fn fingerprint(name: []const u8, id: u32) u64 {
    return @as(u64, std.hash.Crc32.hash(name)) << 32 | std.math.clamp(id, 1, 0xfffffffe);
}

/// Zig accepts only relative paths in build.zig.zon.
fn relative(arena: std.mem.Allocator, io: std.Io, from: std.Io.Dir, to: []const u8) ![]const u8 {
    const target = try std.Io.Dir.cwd().realPathFileAlloc(io, to, arena);
    const base = try from.realPathFileAlloc(io, ".", arena);
    return std.fs.path.relative(arena, base, null, base, target);
}
