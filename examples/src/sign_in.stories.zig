//! Asks for an email address and sends a link to it.
const zbook = @import("zbook");
const sign_in = @import("sign_in.zig");

pub const meta: zbook.Meta = .{ .title = "Forms/Sign in" };
pub const render = sign_in.signIn;
const Story = zbook.Story(sign_in.Args);

pub const empty: Story = .{ .args = .{} };
pub const wrongAddress: Story = .{ .args = .{ .email = "ada@example", .problem = "Enter an address such as ada@example.com." } };
