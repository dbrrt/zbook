const zbook = @import("zbook");
const a = struct {
    pub const meta: zbook.Meta = .{ .title = "Button" };
    pub const big: zbook.Story(struct {}) = .{ .args = .{} };
};
export const count = zbook.index(struct {}, .{a}).len;
