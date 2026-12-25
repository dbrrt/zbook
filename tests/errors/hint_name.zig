const zbook = @import("zbook");
const a = struct {
    pub const meta: zbook.Meta = .{ .title = "Button", .hints = &.{.{ .arg = "lable", .control = .color }} };
    pub fn render(_: *zbook.Html, _: Args) !void {}
    const Args = struct { label: []const u8 = "" };
    pub const big: zbook.Story(Args) = .{ .args = .{} };
};
export fn count() usize {
    return zbook.index(struct {}, .{a}).len;
}
