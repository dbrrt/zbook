//! Stories that go wrong in ways the host has to survive.
const std = @import("std");
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Misbehaving" };
const Args = struct {};
const Echo = struct { word: []const u8 = "x", count: u8 = 1, note: ?[]const u8 = null };

pub fn render(h: *zbook.Html, _: Args) !void {
    try h.element("p", .{}, "fine");
}

pub const fine: zbook.Story(Args) = .{ .args = .{} };
pub const exits: zbook.Story(Args) = .{ .args = .{}, .name = "<Exits>", .render = exit };
pub const hangs: zbook.Story(Args) = .{ .args = .{}, .render = hang };
pub const panics: zbook.Story(Args) = .{ .args = .{}, .render = panic };
pub const loud: zbook.Story(Args) = .{ .args = .{}, .render = shout };
pub const echo: zbook.Story(Echo) = .{ .args = .{}, .render = repeat };
pub const prints: zbook.Story(Args) = .{ .args = .{}, .render = print };

fn exit(_: *zbook.Html, _: Args) !void {
    std.process.exit(3);
}

fn hang(_: *zbook.Html, _: Args) !void {
    while (true) std.atomic.spinLoopHint();
}

fn print(_: *zbook.Html, _: Args) !void {
    _ = std.c.write(1, "hello from a story", 18);
}

fn repeat(h: *zbook.Html, args: Echo) !void {
    try h.open("p", .{});
    try h.print("{s} {d}", .{ args.word, args.count });
    try h.close("p");
}

fn panic(_: *zbook.Html, _: Args) !void {
    @panic("the story panicked");
}

/// More than a pipe holds, so this only returns if someone reads it.
fn shout(h: *zbook.Html, _: Args) !void {
    for (0..4096) |_| std.debug.print("{s}\n", .{"!" ** 63});
    try h.element("p", .{}, "loud");
}
