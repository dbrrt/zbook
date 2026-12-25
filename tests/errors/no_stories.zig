const zbook = @import("zbook");
const a = struct {
    pub const meta: zbook.Meta = .{ .title = "Empty" };
};
export const count = zbook.index(struct {}, .{a}).len;
