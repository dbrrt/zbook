//! Groups what belongs together under one heading.
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Layout/Card" };

const Args = struct {
    title: []const u8 = "Storage",
    body: []const u8 = "Backups are kept for thirty days.",
    used_percent: f32 = 42.5,
    owner: struct { name: []const u8 = "Ada", id: u32 = 7 } = .{},
};

pub fn render(h: *zbook.Html, args: Args) !void {
    try h.open("section", .{ .class = "card", .@"aria-labelledby" = "card-title" });
    try h.element("h2", .{ .id = "card-title" }, args.title);
    try h.element("p", .{}, args.body);
    try h.open("p", .{});
    try h.print("{d:.1}% used by {s} (#{d})", .{ args.used_percent, args.owner.name, args.owner.id });
    try h.close("p");
    try h.close("section");
}

pub const usual: zbook.Story(Args) = .{ .args = .{} };
/// Text has to wrap instead of widening the card.
pub const longText: zbook.Story(Args) = .{ .args = .{
    .title = "Storage for the archive of the northern office",
    .body = "Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunterbeamtengesellschaft <keeps> & everything.",
} };
/// On a small phone.
pub const phone: zbook.Story(Args) = .{ .args = .{}, .canvas = .{ .size = .{ .width = 320, .height = 568 } } };
