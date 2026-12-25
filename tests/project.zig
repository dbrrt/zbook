const zbook = @import("zbook");

pub const globals: []const zbook.Global = &.{.{ .name = "theme", .options = &.{ "light", "dark" } }};
/// Tests run in the root of the repository.
pub const assets = "tests";

pub fn head(h: *zbook.Html) !void {
    try h.open("link", .{ .rel = "stylesheet", .href = "/assets/renderer.zig" });
}

pub const decorators: []const zbook.Decorator = &.{themed};

/// Only shows when it is not the default, so that most tests need not mention it.
fn themed(h: *zbook.Html, scene: zbook.Scene) !void {
    if (@import("std").mem.eql(u8, try scene.global("theme"), "dark")) try h.element("i", .{}, "dark");
    try scene.story(h);
}
