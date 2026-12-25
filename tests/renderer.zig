const std = @import("std");
const zbook = @import("zbook");

pub fn main(init: std.process.Init) !void {
    try zbook.serve(init, .{
        .project = @import("project.zig"),
        .files = &.{@import("misbehaving.stories.zig")},
        .sources = &.{.{ .path = "misbehaving.stories.zig", .text = @embedFile("misbehaving.stories.zig") }},
    });
}
