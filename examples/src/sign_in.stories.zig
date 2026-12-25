//! Asks for an email address and sends a link to it.
const zbook = @import("zbook");
const sign_in = @import("sign_in.zig");

pub const meta: zbook.Meta = .{ .title = "Forms/Sign in" };
pub const render = sign_in.signIn;
const Story = zbook.Story(sign_in.Args);

pub const empty: Story = .{ .args = .{}, .steps = &.{
    .{ .fill = .{ .in = .{ .label = "Email" }, .text = "ada@example.com" } },
    .{ .expect = .{ .element = .{ .label = "Email" }, .is = .{ .value = "ada@example.com" } } },
    .{ .click = .{ .role = .{ .type = "button", .name = "Sign in" } } },
} };
pub const wrongAddress: Story = .{ .args = .{ .email = "ada@example", .problem = "Enter an address such as ada@example.com." } };
