const zbook = @import("zbook");
export fn draw(h: *zbook.Html) void {
    h.open("button", .{ .onclick = "alert(1)" }) catch {};
}
