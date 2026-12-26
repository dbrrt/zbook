//! One story many times on a page, once for every combination of what is chosen to vary.
const std = @import("std");
const zbook = @import("zbook");
const canvas = @import("canvas.zig");
const manager = @import("manager.zig");
const protocol = zbook.protocol;
const Setting = protocol.Setting;

/// Every frame is a page of its own, and nobody compares hundreds.
pub const max_frames = 48;

/// Something that can have several values. The name is what the address calls it, such as "global.theme".
pub const Axis = struct { name: []const u8, values: []const ?[]const u8 };

const widths = [_]?[]const u8{ "320", "480", "768", "1280" };

pub fn axes(arena: std.mem.Allocator, book: protocol.Index, story: protocol.StoryInfo) error{OutOfMemory}![]const Axis {
    var list: std.ArrayList(Axis) = .empty;
    for (story.args) |arg| {
        var values: std.ArrayList(?[]const u8) = .empty;
        switch (arg.type) {
            .boolean => try values.appendSlice(arena, &.{ "false", "true" }),
            .choice, .json => for (arg.options) |option| try values.append(arena, option),
            .integer, .number => if (arg.control == .range) for ([_]f64{ arg.min, arg.max }) |end| try values.append(arena, try std.fmt.allocPrint(arena, "{d}", .{end})),
            .text, .unsupported => {},
        }
        if (values.items.len > 0 and arg.optional) try values.append(arena, null);
        if (values.items.len > 1) try list.append(arena, .{ .name = try std.fmt.allocPrint(arena, "arg.{s}", .{arg.name}), .values = values.items });
    }
    for (book.globals) |g| if (g.options.len > 1) try list.append(arena, .{ .name = try std.fmt.allocPrint(arena, "global.{s}", .{g.name}), .values = try optional(arena, g.options) });
    try list.append(arena, .{ .name = "width", .values = &widths });
    for (canvas.tools) |t| if (std.mem.eql(u8, t.name, "text") or std.mem.eql(u8, t.name, "state") or std.mem.eql(u8, t.name, "motion")) try list.append(arena, .{ .name = try std.fmt.allocPrint(arena, "view.{s}", .{t.name}), .values = try optional(arena, t.options) });
    return list.items;
}

fn optional(arena: std.mem.Allocator, values: []const []const u8) error{OutOfMemory}![]const ?[]const u8 {
    const list = try arena.alloc(?[]const u8, values.len);
    for (list, values) |*to, from| to.* = from;
    return list;
}

/// The address of the grid that says the most about a story without any choice made.
pub fn start(page: manager.Page, s: protocol.StoryInfo) error{OutOfMemory}![]const u8 {
    const all = try axes(page.arena, page.book, s);
    const link = try page.link("grid", s.id, page.view);
    return std.fmt.allocPrint(page.arena, "{s}{c}by={s}", .{ link, @as(u8, if (std.mem.indexOfScalar(u8, link, '?') == null) '?' else '&'), try manager.encoded(page.arena, all[0].name) });
}

pub fn write(h: *zbook.Html, page: manager.Page, s: protocol.StoryInfo, by: []const []const u8) manager.Error!void {
    const all = try axes(page.arena, page.book, s);
    var chosen: std.ArrayList(Axis) = .empty;
    for (all) |axis| for (by) |name| if (std.mem.eql(u8, name, axis.name)) {
        try chosen.append(page.arena, axis);
        break;
    };
    try h.open("header", .{});
    try h.open("h1", .{});
    try h.print("{s} / {s}", .{ s.title, s.name });
    try h.close("h1");
    try h.element("a", .{ .href = try page.link("story", s.id, page.view) }, "Back to the story");
    try h.close("header");
    try h.open("form", .{ .class = "vary", .action = try page.link("grid", s.id, .{}) });
    for (page.view.args) |a| try kept(h, page, if (a.value == null) "null" else "arg", .{ .name = a.name, .value = a.value orelse "1" });
    for (page.view.globals) |g| try kept(h, page, "global", g);
    for (page.view.tools) |t| try kept(h, page, "view", t);
    try h.open("fieldset", .{});
    try h.element("legend", .{}, "Show every");
    for (all) |axis| {
        const is_chosen = for (chosen.items) |c| {
            if (std.mem.eql(u8, c.name, axis.name)) break true;
        } else false;
        try h.open("label", .{});
        try h.open("input", .{ .type = "checkbox", .name = "by", .value = axis.name, .checked = is_chosen });
        try h.text(shortName(axis.name));
        try h.close("label");
    }
    try h.element("button", .{}, "Show");
    try h.close("fieldset");
    try h.close("form");
    if (chosen.items.len == 0) return h.element("p", .{ .class = "empty" }, "Choose what to vary.");

    var total: usize = 1;
    for (chosen.items) |axis| total *|= axis.values.len;
    if (total > max_frames) {
        try h.open("p", .{ .class = "note", .role = "status" });
        try h.print("Showing the first {d} of {d} combinations. Choose less to see the others.", .{ max_frames, total });
        try h.close("p");
    }
    // A static site answers these addresses in the browser, so they need no files of their own.
    var bare = page;
    bare.links.variants = null;
    try h.open("div", .{ .class = "grid" });
    for (0..@min(total, max_frames)) |n| {
        var args: std.ArrayList(Setting) = .empty;
        var globals: std.ArrayList(Setting) = .empty;
        var tools: std.ArrayList(Setting) = .empty;
        try args.appendSlice(page.arena, page.view.args);
        try globals.appendSlice(page.arena, page.view.globals);
        try tools.appendSlice(page.arena, page.view.tools);
        var width: []const u8 = "360";
        var label: std.Io.Writer.Allocating = .init(page.arena);
        // The last one changes fastest, as the digits of a number do.
        var rest = n;
        for (chosen.items, 0..) |axis, i| {
            const stride = after(chosen.items[i + 1 ..]);
            const value = axis.values[(rest / stride) % axis.values.len];
            rest %= stride;
            if (i > 0) label.writer.writeAll(", ") catch return error.OutOfMemory;
            label.writer.print("{s}: {s}", .{ shortName(axis.name), value orelse "no value" }) catch return error.OutOfMemory;
            if (std.mem.cutPrefix(u8, axis.name, "arg.")) |name| {
                try set(page.arena, &args, name, value);
            } else if (std.mem.cutPrefix(u8, axis.name, "global.")) |name| {
                try set(page.arena, &globals, name, value);
            } else if (std.mem.cutPrefix(u8, axis.name, "view.")) |name| {
                try set(page.arena, &tools, name, value);
            } else width = value.?;
        }
        const view: @TypeOf(page.view) = .{ .args = args.items, .globals = globals.items, .tools = tools.items };
        try h.open("figure", .{});
        try h.element("figcaption", .{}, label.written());
        try h.open("iframe", .{
            .title = label.written(),
            .src = try bare.link("preview", s.id, try view.changes(page.arena, s, page.book.globals)),
            .width = width,
            .height = 160,
            .loading = "lazy",
        });
        try h.close("iframe");
        try h.close("figure");
    }
    try h.close("div");
}

fn after(list: []const Axis) usize {
    var product: usize = 1;
    for (list) |axis| product *|= axis.values.len;
    return product;
}

fn kept(h: *zbook.Html, page: manager.Page, kind: []const u8, setting: Setting) manager.Error!void {
    try h.open("input", .{ .type = "hidden", .name = try std.fmt.allocPrint(page.arena, "{s}.{s}", .{ kind, setting.name }), .value = setting.value });
}

fn shortName(name: []const u8) []const u8 {
    return name[if (std.mem.indexOfScalar(u8, name, '.')) |i| i + 1 else 0..];
}

fn set(arena: std.mem.Allocator, list: *std.ArrayList(Setting), name: []const u8, value: ?[]const u8) error{OutOfMemory}!void {
    for (list.items) |*known| if (std.mem.eql(u8, known.name, name)) {
        known.value = value;
        return;
    };
    try list.append(arena, .{ .name = name, .value = value });
}
