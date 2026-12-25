const std = @import("std");
const zbook = @import("zbook");

pub fn build(b: *std.Build) void {
    zbook.addStories(b, .{
        .dir = "src",
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
}
