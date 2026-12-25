//! Stories that go wrong in ways the host has to survive.
const std = @import("std");
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Misbehaving" };
const Args = struct {};

pub fn render(h: *zbook.Html, _: Args) !void {
    try h.element("p", .{}, "fine");
}

pub const fine: zbook.Story(Args) = .{ .args = .{} };
pub const exits: zbook.Story(Args) = .{ .args = .{}, .name = "<Exits>", .render = exit };
pub const hangs: zbook.Story(Args) = .{ .args = .{}, .render = hang };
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
