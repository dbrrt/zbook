//! Rows of a name and an amount, with something below them.
const std = @import("std");
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Data/List", .hints = &.{
    .{ .arg = "color", .control = .color, .group = "Look" },
    .{ .arg = "gap", .control = .{ .range = .{ .min = 0, .max = 40 } }, .group = "Look" },
} };

const Row = struct { name: []const u8, amount: i32 = 0, is_new: bool = false };

const Args = struct {
    rows: []const Row = &.{ .{ .name = "Tea", .amount = 4 }, .{ .name = "Bread", .amount = 2, .is_new = true } },
    /// Shown in small print, if there is one.
    note: ?struct { text: []const u8, author: []const u8 = "Ada" } = null,
    /// What is below the rows.
    footer: union(enum) { nothing, total, text: []const u8 } = .total,
    color: []const u8 = "#1f2125",
    gap: u8 = 4,
};

pub fn render(h: *zbook.Html, args: Args) !void {
    var style: [100]u8 = undefined;
    try h.open("ul", .{ .style = try std.fmt.bufPrint(&style, "color: {s}; display: grid; gap: {d}px", .{ args.color, args.gap }) });
    var total: i64 = 0;
    for (args.rows) |row| {
        total += row.amount;
        try h.open("li", .{});
        try h.print("{s}: {d}", .{ row.name, row.amount });
        if (row.is_new) try h.element("strong", .{}, " New");
        try h.close("li");
    }
    try h.close("ul");
    switch (args.footer) {
        .nothing => {},
        .total => {
            try h.open("p", .{});
            try h.print("Total: {d}", .{total});
            try h.close("p");
        },
        .text => |text| try h.element("p", .{}, text),
    }
    if (args.note) |note| {
        try h.open("small", .{});
        try h.print("{s} ({s})", .{ note.text, note.author });
        try h.close("small");
    }
}

pub const usual: zbook.Story(Args) = .{ .args = .{} };
pub const empty: zbook.Story(Args) = .{ .args = .{ .rows = &.{}, .footer = .{ .text = "Nothing here yet." } } };
