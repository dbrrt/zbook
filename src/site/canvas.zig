//! How zbook presents a preview: its size, background, zoom, and aids for looking closely. Each is a
//! choice in the toolbar and `view.<name>=<option>` in the address. A story can set its own defaults.
const std = @import("std");
const zbook = @import("zbook");
const Setting = zbook.protocol.Setting;

pub const tools = [_]zbook.protocol.Global{
    .{ .name = "size", .options = &.{ "full", "320x568", "390x844", "768x1024", "1280x800" } },
    .{ .name = "background", .options = &.{ "none", "light", "dark", "checkered" } },
    .{ .name = "zoom", .options = &.{ "100", "50", "75", "125", "150", "200", "400" } },
    .{ .name = "outlines", .options = &.{ "off", "on" } },
    .{ .name = "measure", .options = &.{ "off", "on" } },
    .{ .name = "state", .options = &.{ "off", "hover", "focus", "active", "disabled" } },
    .{ .name = "motion", .options = &.{ "as is", "slow", "reduced", "0%", "25%", "50%", "75%", "100%" } },
    .{ .name = "text", .options = &@import("stress.zig").options },
};

pub const Size = struct { width: u16, height: u16 };

/// Reads "390x844". Null for "full" and for anything that is not a size.
pub fn size(text: []const u8) ?Size {
    const x = std.mem.indexOfScalar(u8, text, 'x') orelse return null;
    const parsed: Size = .{
        .width = std.fmt.parseInt(u16, text[0..x], 10) catch return null,
        .height = std.fmt.parseInt(u16, text[x + 1 ..], 10) catch return null,
    };
    return if (parsed.width == 0 or parsed.height == 0) null else parsed;
}

pub fn accepts(tool: zbook.protocol.Global, value: []const u8) bool {
    for (tool.options) |option| if (std.mem.eql(u8, option, value)) return true;
    return std.mem.eql(u8, tool.name, "size") and size(value) != null;
}

/// What a tool is set to when the address does not say.
pub fn default(tool: zbook.protocol.Global, canvas: []const Setting) []const u8 {
    for (canvas) |c| if (std.mem.eql(u8, c.name, tool.name)) if (c.value) |v| if (accepts(tool, v)) return v;
    return tool.options[0];
}

fn choice(name: []const u8, chosen: []const Setting, canvas: []const Setting) []const u8 {
    for (chosen) |c| if (std.mem.eql(u8, c.name, name)) if (c.value) |v| return v;
    for (tools) |tool| if (std.mem.eql(u8, tool.name, name)) return default(tool, canvas);
    unreachable;
}

/// Writes what the preview needs into its head. The size is up to the frame around it.
pub fn write(h: *zbook.Html, links: @import("site.zig").Links, chosen: []const Setting, canvas: []const Setting) zbook.Html.Error!void {
    // One script for both, and before the others.
    const force = [_][]const u8{ choice("state", chosen, canvas), choice("motion", chosen, canvas) };
    if (!std.mem.eql(u8, force[0], "off") or !std.mem.eql(u8, force[1], "as is")) {
        try h.out.writeAll("<script src=\"");
        try zbook.escape(h.out, links.root);
        // These are options of the tools, so they need no escaping.
        try h.out.writeAll("_zbook/force.js\"");
        if (!std.mem.eql(u8, force[0], "off")) try h.out.print(" data-state=\"{s}\"", .{force[0]});
        try h.out.print(" data-motion=\"{s}\"></script>", .{force[1]});
    }
    for (tools[1..]) |tool| {
        const value = choice(tool.name, chosen, canvas);
        if (std.mem.eql(u8, tool.name, "state") or std.mem.eql(u8, tool.name, "motion")) continue;
        if (std.mem.eql(u8, value, tool.options[0])) continue;
        if (std.mem.eql(u8, tool.name, "measure")) {
            try @import("manager.zig").script(h, links, "measure.js");
            continue;
        }
        if (std.mem.eql(u8, tool.name, "text")) {
            if (std.mem.eql(u8, value, "right to left")) try h.markup(zbook.raw("<script>document.documentElement.dir=\"rtl\"</script>"));
            continue;
        }
        try h.open("style", .{});
        if (std.mem.eql(u8, tool.name, "zoom")) {
            // One of the options, so it needs no escaping.
            try h.markup(zbook.raw("html{zoom:"));
            try h.markup(zbook.raw(value));
            try h.markup(zbook.raw("%}"));
        } else if (std.mem.eql(u8, tool.name, "outlines")) {
            try h.markup(zbook.raw("body *{outline:1px solid #d0f!important}"));
        } else {
            try h.markup(zbook.raw(if (std.mem.eql(u8, value, "light"))
                "html,body{background:#fff!important}"
            else if (std.mem.eql(u8, value, "dark"))
                "html,body{background:#111!important}"
            else
                "html{background:repeating-conic-gradient(#ccc 0 25%,#fff 0 50%) 0 0/20px 20px!important}body{background:none!important}"));
        }
        try h.close("style");
    }
}

const testing = std.testing;

test size {
    try testing.expectEqual(Size{ .width = 390, .height = 844 }, size("390x844").?);
    for ([_][]const u8{ "full", "", "x", "390", "0x5", "5x0", "99999x5", "3x4x5", "-3x4" }) |text| try testing.expectEqual(null, size(text));
}

test "the address outranks the story, and the story outranks the defaults" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var h: zbook.Html = .init(&out.writer);
    try write(&h, .{}, &.{}, &.{});
    try testing.expectEqualStrings("", out.written());
    const own = [_]Setting{ .{ .name = "background", .value = "dark" }, .{ .name = "zoom", .value = "</style>" } };
    try write(&h, .{}, &.{}, &own);
    try testing.expectEqualStrings("<style>html,body{background:#111!important}</style>", out.written());
    out.clearRetainingCapacity();
    try write(&h, .{}, &.{ .{ .name = "background", .value = "none" }, .{ .name = "zoom", .value = "50" } }, &own);
    try testing.expectEqualStrings("<style>html{zoom:50%}</style>", out.written());
}
