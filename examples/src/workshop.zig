const zbook = @import("zbook");

pub const brand: zbook.Brand = .{ .name = "zbook examples" };
pub const assets = "public";
pub const globals: []const zbook.Global = &.{.{ .name = "theme", .options = &.{ "light", "dark" } }};
pub const decorators: []const zbook.Decorator = &.{page};

pub fn head(h: *zbook.Html) !void {
    try h.open("link", .{ .rel = "stylesheet", .href = "/assets/app.css" });
    try h.open("script", .{ .src = "/assets/app.js", .@"defer" = true });
    try h.close("script");
}

fn page(h: *zbook.Html, scene: zbook.Scene) !void {
    try h.open("div", .{ .class = "page", .@"data-theme" = try scene.global("theme") });
    try scene.story(h);
    try h.close("div");
}
