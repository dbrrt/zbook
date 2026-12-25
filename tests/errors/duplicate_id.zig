const zbook = @import("zbook");
const Args = struct {};
fn draw(_: *zbook.Html, _: Args) !void {}
const a = struct {
    pub const meta: zbook.Meta = .{ .title = "Forms/Button" };
    pub const render = draw;
    pub const big: zbook.Story(Args) = .{ .args = .{} };
};
const b = struct {
    pub const meta: zbook.Meta = .{ .title = "forms button" };
    pub const render = draw;
    pub const Big: zbook.Story(Args) = .{ .args = .{} };
};
export const count = zbook.index(struct {}, .{ a, b }).len;
