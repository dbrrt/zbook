//! Writes the results of `zbook test` for other programs, and a page to compare images on.
const std = @import("std");
const zbook = @import("zbook");
const check = @import("check.zig");
const Result = check.Result;

pub fn json(out: *std.Io.Writer, results: []const Result) std.Io.Writer.Error!void {
    try std.json.Stringify.value(.{ .results = results }, .{ .whitespace = .indent_2 }, out);
    try out.writeByte('\n');
}

/// The format of JUnit, which most services for continuous integration read.
pub fn junit(out: *std.Io.Writer, results: []const Result) std.Io.Writer.Error!void {
    var failures: usize = 0;
    var skipped: usize = 0;
    for (results) |r| switch (r.state) {
        .failed => failures += 1,
        .skipped => skipped += 1,
        .passed, .updated => {},
    };
    try out.print("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites>\n<testsuite name=\"zbook\" tests=\"{d}\" failures=\"{d}\" errors=\"0\" skipped=\"{d}\">\n", .{ results.len, failures, skipped });
    for (results) |r| {
        try out.writeAll("<testcase classname=\"");
        try escape(out, r.story);
        try out.print("\" name=\"{t}\"", .{r.check});
        switch (r.state) {
            .passed, .updated => try out.writeAll("/>\n"),
            .skipped => try out.writeAll("><skipped/></testcase>\n"),
            .failed => {
                try out.writeAll("><failure message=\"");
                try escape(out, r.message[0 .. std.mem.indexOfScalar(u8, r.message, '\n') orelse r.message.len]);
                try out.writeAll("\">");
                try escape(out, r.message);
                try out.writeAll("</failure></testcase>\n");
            },
        }
    }
    try out.writeAll("</testsuite>\n</testsuites>\n");
}

/// XML cannot hold most control characters, not even escaped.
fn escape(out: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    if (!std.unicode.utf8ValidateSlice(text)) return escape(out, "(not UTF-8)");
    for (text) |c| switch (c) {
        '&' => try out.writeAll("&amp;"),
        '<' => try out.writeAll("&lt;"),
        '>' => try out.writeAll("&gt;"),
        '"' => try out.writeAll("&quot;"),
        '\t', '\n' => try out.writeByte(c),
        0...8, 11...31 => try out.writeAll("\u{fffd}"),
        else => try out.writeByte(c),
    };
}

/// Shows each story of `failed` as it was and as it is. The images are next to the page.
pub fn review(out: *std.Io.Writer, failed: []const Result) !void {
    var h: zbook.Html = .init(out);
    try out.writeAll("<!doctype html>");
    try h.open("html", .{ .lang = "en" });
    try h.open("head", .{});
    try h.open("meta", .{ .charset = "utf-8" });
    try h.element("title", .{}, "Changed stories - zbook");
    try h.markup(zbook.raw(
        \\<style>
        \\:root { color-scheme: light dark; }
        \\body { max-width: 1600px; margin: 24px auto; padding: 0 24px; font: 16px/1.5 system-ui, sans-serif; }
        \\h2 { margin: 40px 0 4px; font-size: 20px; }
        \\.images { display: grid; grid-template-columns: repeat(3, 1fr); gap: 16px; }
        \\figure { min-width: 0; margin: 0; }
        \\img { display: block; max-width: 100%; border: 1px solid #888; }
        \\.both { position: relative; isolation: isolate; }
        \\.both img + img { position: absolute; inset: 0 auto auto 0; mix-blend-mode: difference; }
        \\</style>
    ));
    try h.close("head");
    try h.open("body", .{});
    try h.element("h1", .{}, "Changed stories");
    try h.element("p", .{}, "Black in the third image is what stayed the same. To accept the changes, run: zbook test --screenshots --update");
    for (failed) |r| {
        var names: [2][512]u8 = undefined;
        const before = std.fmt.bufPrint(&names[0], "{s}.before.png", .{r.story}) catch continue;
        const after = std.fmt.bufPrint(&names[1], "{s}.after.png", .{r.story}) catch continue;
        try h.element("h2", .{}, r.story);
        try h.element("p", .{}, r.message);
        try h.open("div", .{ .class = "images" });
        for ([_][]const []const u8{ &.{before}, &.{after}, &.{ before, after } }, [_][]const u8{ "Before", "After", "Difference" }) |images, title| {
            try h.open("figure", .{});
            try h.element("figcaption", .{}, title);
            try h.open("div", .{ .class = if (images.len > 1) "both" else null });
            for (images) |image| try h.open("img", .{ .src = image, .alt = title });
            try h.close("div");
            try h.close("figure");
        }
        try h.close("div");
    }
    try h.close("body");
    try h.close("html");
    try h.finish();
}

test junit {
    var buffer: [1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try junit(&out, &.{
        .{ .story = "a--b", .state = .passed },
        .{ .story = "a--b", .check = .steps, .state = .failed, .message = "Step 1: \"<x>\"\n  no\x1b[0m" },
        .{ .story = "a--c", .check = .steps, .state = .skipped },
    });
    try std.testing.expectEqualStrings(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<testsuites>
        \\<testsuite name="zbook" tests="3" failures="1" errors="0" skipped="1">
        \\<testcase classname="a--b" name="markup"/>
        \\<testcase classname="a--b" name="steps"><failure message="Step 1: &quot;&lt;x&gt;&quot;">Step 1: &quot;&lt;x&gt;&quot;
        \\  no�[0m</failure></testcase>
        \\<testcase classname="a--c" name="steps"><skipped/></testcase>
        \\</testsuite>
        \\</testsuites>
        \\
    , out.buffered());
}
