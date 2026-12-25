const std = @import("std");

pub const StoriesOptions = struct {
    /// Searched, with everything below it, for files that end in ".stories.zig", and for Markdown files,
    /// which become pages. Relative to build.zig.
    /// Story files can import anything inside it.
    dir: []const u8,
    /// A file in `dir`, relative to it, that applies to every story. It can declare `globals`,
    /// `decorators`, `head`, `assets`, and `brand`.
    project: ?[]const u8 = null,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    /// Modules the stories and components import by name. "zbook" is always there.
    imports: []const std.Build.Module.Import = &.{},
    /// The name of the zbook dependency in build.zig.zon.
    dependency: []const u8 = "zbook",
};

/// Adds the step "zbook-stories", which `zbook dev` uses to build a project's stories.
pub fn addStories(b: *std.Build, options: StoriesOptions) void {
    const zbook = b.dependency(options.dependency, .{ .target = options.target, .optimize = options.optimize });
    const dir = std.mem.trim(u8, options.dir, "/");
    if (dir.len == 0 or std.mem.eql(u8, dir, ".") or std.mem.indexOf(u8, dir, "..") != null)
        std.debug.panic("zbook: .dir must name a directory below build.zig, not \"{s}\"", .{options.dir});

    // One module holds everything, so that story files can share components through relative imports.
    // Its root has to sit above them, hence the copy.
    const files = b.addWriteFiles();
    _ = files.addCopyDirectory(b.path(dir), dir, .{});
    const module = b.createModule(.{
        .root_source_file = files.add("zbook_stories.zig", root(b, dir, options.project)),
        .target = options.target,
        .optimize = options.optimize,
        .imports = options.imports,
    });
    module.addImport("zbook", zbook.module("zbook"));
    const exe = b.addExecutable(.{ .name = "zbook-stories", .root_module = module });
    b.step("zbook-stories", "Build the stories for zbook").dependOn(&b.addInstallArtifact(exe, .{}).step);

    // The modules in `imports` are built for the target they were made for, so they are left as they are.
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_zbook = b.dependency(options.dependency, .{ .target = wasm_target, .optimize = .ReleaseSmall });
    const wasm_module = b.createModule(.{
        .root_source_file = files.add("zbook_wasm.zig",
            \\const wasm = @import("site").wasm;
            \\pub const panic = wasm.panic;
            \\comptime {
            \\    wasm.exportFor(@import("zbook_stories.zig").book);
            \\}
            \\
        ),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
        .strip = true,
        .imports = options.imports,
    });
    wasm_module.addImport("zbook", wasm_zbook.module("zbook"));
    wasm_module.addImport("site", wasm_zbook.module("site"));
    const wasm = b.addExecutable(.{ .name = "zbook-wasm", .root_module = wasm_module });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    b.step("zbook-wasm", "Build the stories for a static site").dependOn(&b.addInstallArtifact(wasm, .{}).step);
}

fn root(b: *std.Build, dir: []const u8, project: ?[]const u8) []const u8 {
    const io = b.graph.io;
    const failed = "zbook: cannot read \"{s}\": {t}";
    var opened = b.build_root.handle.openDir(io, dir, .{ .iterate = true }) catch |e| std.debug.panic(failed, .{ dir, e });
    defer opened.close(io);
    if (project) |file| opened.access(io, file, .{}) catch |e| std.debug.panic(failed, .{ b.pathJoin(&.{ dir, file }), e });
    var walker = opened.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();
    var names: std.ArrayList([]const u8) = .empty;
    while (walker.next(io) catch |e| std.debug.panic(failed, .{ dir, e })) |entry| {
        if (entry.kind == .file and (std.mem.endsWith(u8, entry.basename, ".zig") or std.mem.endsWith(u8, entry.basename, ".md")))
            names.append(b.allocator, b.dupe(entry.path)) catch @panic("OOM");
    }
    // Directory order differs between machines.
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var out: std.Io.Writer.Allocating = .init(b.allocator);
    writeRoot(b, &out.writer, dir, project, names.items) catch @panic("OOM");
    return out.written();
}

fn writeRoot(b: *std.Build, out: *std.Io.Writer, dir: []const u8, project: ?[]const u8, names: []const []const u8) !void {
    try out.print(
        \\const std = @import("std");
        \\pub const book: @import("zbook").Book = .{{
        \\    .project = {s},
        \\    .files = &.{{
        \\
    , .{if (project) |file| importing(b, dir, file) else "struct {}"});
    for (names) |name| if (std.mem.endsWith(u8, name, ".stories.zig")) try out.print("        {s},\n", .{importing(b, dir, name)});
    try out.writeAll(
        \\    },
        \\    .sources = &.{
        \\
    );
    for (names) |name| if (std.mem.endsWith(u8, name, ".zig")) try embed(b, out, dir, name);
    try out.writeAll(
        \\    },
        \\    .pages = &.{
        \\
    );
    for (names) |name| if (std.mem.endsWith(u8, name, ".md")) try embed(b, out, dir, name);
    try out.writeAll(
        \\    },
        \\};
        \\pub fn main(init: std.process.Init) !void {
        \\    try @import("zbook").serve(init, book);
        \\}
        \\
    );
}

fn embed(b: *std.Build, out: *std.Io.Writer, dir: []const u8, name: []const u8) !void {
    const path = b.fmt("{f}/{f}", .{ std.zig.fmtString(dir), std.zig.fmtString(name) });
    try out.print("        .{{ .path = \"{s}\", .text = @embedFile(\"{s}\") }},\n", .{ path, path });
}

fn importing(b: *std.Build, dir: []const u8, file: []const u8) []const u8 {
    return b.fmt("@import(\"{f}/{f}\")", .{ std.zig.fmtString(dir), std.zig.fmtString(file) });
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zbook = b.addModule("zbook", .{ .root_source_file = b.path("src/zbook.zig"), .target = target, .optimize = optimize });
    const bolt = b.dependency("bolt", .{ .target = target, .optimize = optimize });
    const site = b.addModule("site", .{ .root_source_file = b.path("src/site/site.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "zbook", .module = zbook }} });
    const host_imports = [_]std.Build.Module.Import{
        .{ .name = "zbook", .module = zbook },
        .{ .name = "site", .module = site },
        .{ .name = "bolt", .module = bolt.module("bolt") },
    };
    const host = b.addExecutable(.{ .name = "zbook", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &host_imports,
    }) });
    b.installArtifact(host);

    const test_step = b.step("test", "Run every test that needs no browser");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "library", .root_module = zbook })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "site", .root_module = site })).step);

    const fixture = b.addExecutable(.{ .name = "renderer-fixture", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "zbook", .module = zbook }},
    }) });
    const test_options = b.addOptions();
    test_options.addOptionPath("renderer_fixture", fixture.getEmittedBin());
    const host_tests = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &host_imports,
    });
    host_tests.addOptions("test_options", test_options);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "host", .root_module = host_tests })).step);

    const examples = b.step("test-examples", "Check the examples, with Node and Chrome where they are installed");
    const out = b.addRunArtifact(host);
    out.setCwd(b.path("examples"));
    out.addArgs(&.{ "build", "--out" });
    const static_site = out.addOutputDirectoryArg("site");
    out.has_side_effects = true;
    examples.dependOn(&out.step);
    const compared = b.addRunArtifact(host);
    compared.setCwd(b.path("examples"));
    compared.addArg("test");
    const chrome_missing = "SKIPPED: this needs Chrome.";
    const has_chrome = b.graph.environ_map.contains("CHROME") or
        if (b.findProgram(&.{ "google-chrome", "google-chrome-stable", "chromium", "chromium-browser" }, &.{})) |_| true else |_| false;
    if (!has_chrome) {
        compared.addArg("--no-browser");
        examples.dependOn(&b.addSystemCommand(&.{ "echo", chrome_missing }).step);
    }
    compared.has_side_effects = true;
    // Both build the examples.
    compared.step.dependOn(&out.step);
    examples.dependOn(&compared.step);
    if (b.findProgram(&.{"node"}, &.{})) |node| {
        const compare = b.addSystemCommand(&.{node});
        compare.addFileArg(b.path("tests/wasm.mjs"));
        compare.addDirectoryArg(static_site);
        examples.dependOn(&compare.step);
    } else |_| examples.dependOn(&b.addSystemCommand(&.{ "echo", "SKIPPED: comparing WebAssembly with the server needs Node." }).step);

    const js_tests = b.step("test-js", "Check stories in JavaScript, with the runtimes and frameworks that are installed");
    if (b.findProgram(&.{"node"}, &.{})) |node| {
        const same = b.addSystemCommand(&.{node});
        same.addFileArg(b.path("tests/csf/check.mjs"));
        // It reads files next to it, which the build does not know of.
        same.has_side_effects = true;
        js_tests.dependOn(&same.step);
        if (has_chrome) {
            const projects = b.addSystemCommand(&.{node});
            projects.addFileArg(b.path("tests/js/check.mjs"));
            projects.addArtifactArg(host);
            _ = projects.addOutputDirectoryArg("projects");
            projects.has_side_effects = true;
            js_tests.dependOn(&projects.step);
        } else js_tests.dependOn(&b.addSystemCommand(&.{ "echo", chrome_missing }).step);
    } else |_| js_tests.dependOn(&b.addSystemCommand(&.{ "echo", "SKIPPED: stories in JavaScript need Node." }).step);

    const browser_tests = b.step("test-browser", "Check steps, accessibility rules, and screenshots in Chrome");
    if (has_chrome) {
        // Many of these stories have to fail, each for the reason written down in expected.json.
        const first = b.addRunArtifact(host);
        first.setCwd(b.path("tests/browser"));
        first.addArgs(&.{ "test", "--screenshots", "--update", "--snapshots" });
        const copies = first.addOutputDirectoryArg("copies");
        first.has_side_effects = true;
        first.expectExitCode(1);
        const second = b.addRunArtifact(host);
        second.setCwd(b.path("tests/browser"));
        second.addArgs(&.{ "test", "--screenshots", "--snapshots" });
        second.addDirectoryArg(copies);
        second.addArg("--json");
        const results = second.addOutputFileArg("results.json");
        second.has_side_effects = true;
        second.expectExitCode(1);
        const same = b.addSystemCommand(&.{ "diff", "-u" });
        same.addFileArg(b.path("tests/browser/expected.json"));
        same.addFileArg(results);
        browser_tests.dependOn(&same.step);
    } else browser_tests.dependOn(&b.addSystemCommand(&.{ "echo", chrome_missing }).step);

    // Mistakes that must be refused by the compiler, with a message that says what is wrong.
    for ([_][2][]const u8{
        .{ "duplicate_id", "duplicate story id \"forms-button--big\": used by \"Forms/Button / Big\" and \"forms button / Big\"" },
        .{ "no_stories", "no_stories.a: no stories found; declare one as `pub const name: zbook.Story(Args) = .{ .args = .{} };`" },
        .{ "no_render", "no_render.a: \"big\" has nothing to render; add `pub fn render(h: *zbook.Html, args: Args) !void`" },
        .{ "hint_type", "hint_type.a: the hint for \"label\" does not fit: range is for numbers, and this is text" },
        .{ "hint_name", "hint_name.a: the hint for \"lable\" matches no argument" },
        .{ "event_handler", "the attribute \"onclick\" holds code, which escaping cannot make safe; pass zbook.raw(...)" },
    }) |case| {
        const object = b.addObject(.{ .name = case[0], .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/errors/{s}.zig", .{case[0]})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zbook", .module = zbook }},
        }) });
        object.expect_errors = .{ .contains = b.fmt("error: {s}", .{case[1]}) };
        test_step.dependOn(&object.step);
    }
}
