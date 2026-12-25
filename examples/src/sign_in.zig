const zbook = @import("zbook");
const button = @import("button.zig");

pub const Args = struct {
    email: []const u8 = "",
    /// Shown below the field it is about.
    problem: ?[]const u8 = null,
    submit: button.Args = .{ .label = "Sign in" },
};

pub fn signIn(h: *zbook.Html, args: Args) !void {
    try h.open("form", .{ .action = "/sign-in", .method = "post" });
    try h.open("div", .{ .class = "field" });
    try h.element("label", .{ .@"for" = "email" }, "Email");
    try h.open("input", .{
        .id = "email",
        .name = "email",
        .type = "email",
        .required = true,
        .autocomplete = "email",
        .value = args.email,
        .@"aria-describedby" = if (args.problem != null) @as(?[]const u8, "email-problem") else null,
        .@"aria-invalid" = if (args.problem != null) @as(?bool, true) else null,
    });
    if (args.problem) |problem| try h.element("p", .{ .id = "email-problem", .class = "error" }, problem);
    try h.close("div");
    try h.element("button", .{ .class = "button button-primary", .disabled = args.submit.disabled }, args.submit.label);
    try h.close("form");
}
