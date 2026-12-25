const zbook = @import("zbook");

pub const Kind = enum { primary, secondary };

pub const Args = struct {
    /// Says what happens, starting with a verb.
    label: []const u8 = "Save changes",
    /// Use one primary button on a page at most.
    kind: Kind = .primary,
    disabled: bool = false,
};

pub fn button(h: *zbook.Html, args: Args) !void {
    try h.element("button", .{
        .type = "button",
        .class = switch (args.kind) {
            .primary => "button button-primary",
            .secondary => "button",
        },
        .disabled = args.disabled,
    }, args.label);
}
