const zbook = @import("zbook");

pub const globals: []const zbook.Global = &.{.{ .name = "theme", .options = &.{ "light", "dark" } }};
pub const decorators: []const zbook.Decorator = &.{themed};

/// Only shows when it is not the default, so that most tests need not mention it.
fn themed(h: *zbook.Html, scene: zbook.Scene) !void {
    if (@import("std").mem.eql(u8, try scene.global("theme"), "dark")) try h.element("i", .{}, "dark");
    try scene.story(h);
}
