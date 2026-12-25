//! Starts an action. To go to another page, use a link.
const zbook = @import("zbook");
const button = @import("button.zig");

pub const meta: zbook.Meta = .{ .title = "Forms/Button", .tags = &.{"stable"} };
pub const render = button.button;
const Story = zbook.Story(button.Args);

pub const primary: Story = .{ .args = .{} };
/// For everything next to the primary button.
pub const secondary: Story = .{ .args = .{ .kind = .secondary, .label = "Cancel" } };
pub const disabled: Story = .{ .args = .{ .disabled = true } };
