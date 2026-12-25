//! Says in words what a story's steps do.
const std = @import("std");
const zbook = @import("zbook");
const Step = zbook.Step;

pub fn write(out: *std.Io.Writer, step: Step) std.Io.Writer.Error!void {
    switch (step) {
        .click => |element| {
            try out.writeAll("Click ");
            try writeElement(out, element);
        },
        .fill => |fill| {
            try out.writeAll("Fill ");
            try writeElement(out, fill.in);
            try out.print(" with \"{s}\"", .{fill.text});
        },
        .press => |key| try out.print("Press {s}", .{key}),
        .expect => |expect| {
            try out.writeAll("Expect ");
            try writeElement(out, expect.element);
            switch (expect.is) {
                .focused => try out.writeAll(" to have the focus"),
                .text => |text| try out.print(" to have the text \"{s}\"", .{text}),
                .contains => |text| try out.print(" to contain \"{s}\"", .{text}),
                .value => |value| try out.print(" to have the value \"{s}\"", .{value}),
                .attribute => |a| if (a.value) |value|
                    try out.print(" to have {s}=\"{s}\"", .{ a.name, value })
                else
                    try out.print(" to have no {s}", .{a.name}),
                .visible, .hidden, .disabled, .enabled, .checked, .unchecked => try out.print(" to be {t}", .{expect.is}),
            }
        },
    }
}

fn writeElement(out: *std.Io.Writer, element: zbook.Element) std.Io.Writer.Error!void {
    switch (element) {
        .role => |role| {
            try out.print("the {s}", .{role.type});
            if (role.name) |name| try out.print(" \"{s}\"", .{name});
        },
        .label => |label| try out.print("the field \"{s}\"", .{label}),
        .text => |text| try out.print("the text \"{s}\"", .{text}),
        .css => |css| try out.print("the element {s}", .{css}),
    }
}

test write {
    const button: zbook.Element = .{ .role = .{ .type = "button", .name = "Save" } };
    const cases = [_]struct { Step, []const u8 }{
        .{ .{ .click = button }, "Click the button \"Save\"" },
        .{ .{ .fill = .{ .in = .{ .label = "Email" }, .text = "a@b" } }, "Fill the field \"Email\" with \"a@b\"" },
        .{ .{ .press = "Escape" }, "Press Escape" },
        .{ .{ .expect = .{ .element = .{ .css = ".x" }, .is = .hidden } }, "Expect the element .x to be hidden" },
        .{ .{ .expect = .{ .element = .{ .text = "Hi" }, .is = .{ .attribute = .{ .name = "open" } } } }, "Expect the text \"Hi\" to have no open" },
    };
    for (cases) |case| {
        var buffer: [128]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        try write(&out, case[0]);
        try std.testing.expectEqualStrings(case[1], out.buffered());
    }
}
