const std = @import("std");
const zbook = @import("zbook");

pub fn main(init: std.process.Init) !void {
    try zbook.serve(init, @import("project.zig"), .{@import("misbehaving.stories.zig")});
}
