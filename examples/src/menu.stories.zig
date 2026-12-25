//! Keeps links out of the way until someone asks for them. public/app.js opens and closes it.
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Navigation/Menu" };

const Args = struct { label: []const u8 = "Account" };

pub fn render(h: *zbook.Html, args: Args) !void {
    try h.element("button", .{ .type = "button", .class = "button", .@"aria-expanded" = false, .@"aria-controls" = "menu" }, args.label);
    try h.open("ul", .{ .id = "menu", .hidden = true });
    for ([_][2][]const u8{ .{ "/settings", "Settings" }, .{ "/sign-out", "Sign out" } }) |link| {
        try h.open("li", .{});
        try h.element("a", .{ .href = link[0] }, link[1]);
        try h.close("li");
    }
    try h.close("ul");
}

const button: zbook.Element = .{ .role = .{ .type = "button", .name = "Account" } };
const settings: zbook.Element = .{ .role = .{ .type = "link", .name = "Settings" } };

pub const closed: zbook.Story(Args) = .{ .args = .{} };
/// Escape closes the menu and returns to the button.
pub const opensAndCloses: zbook.Story(Args) = .{ .args = .{}, .steps = &.{
    .{ .expect = .{ .element = settings, .is = .hidden } },
    .{ .click = button },
    .{ .expect = .{ .element = settings, .is = .visible } },
    .{ .expect = .{ .element = button, .is = .{ .attribute = .{ .name = "aria-expanded", .value = "true" } } } },
    .{ .press = "Escape" },
    .{ .expect = .{ .element = settings, .is = .hidden } },
    .{ .expect = .{ .element = button, .is = .focused } },
} };
