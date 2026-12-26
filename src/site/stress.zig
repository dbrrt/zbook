//! Changes the text that a story is given, to show whether its layout holds.
const std = @import("std");
const zbook = @import("zbook");
const Setting = zbook.protocol.Setting;

pub const options = [_][]const u8{ "as is", "long", "accented", "right to left", "empty" };

/// `args` with every text argument changed, for a render request.
pub fn apply(arena: std.mem.Allocator, kind: []const u8, story: zbook.protocol.StoryInfo, args: []const Setting) error{OutOfMemory}![]const Setting {
    // Turning the page around does not change the text.
    if (std.mem.eql(u8, kind, options[0]) or std.mem.eql(u8, kind, "right to left")) return args;
    var list: std.ArrayList(Setting) = .empty;
    for (args) |a| if (!isText(story, a.name)) try list.append(arena, a);
    for (story.args) |own| if (isText(story, own.name)) {
        const value = for (args) |a| {
            if (std.mem.eql(u8, a.name, own.name)) break a.value;
        } else own.value;
        // Without a value there is no text to change.
        try list.append(arena, .{ .name = own.name, .value = if (value) |text| try changed(arena, kind, text) else null });
    };
    return list.items;
}

fn isText(story: zbook.protocol.StoryInfo, name: []const u8) bool {
    // A color or a date with accents is not one anymore.
    for (story.args) |a| if (std.mem.eql(u8, a.name, name)) return a.type == .text and a.control == .usual;
    return false;
}

fn changed(arena: std.mem.Allocator, kind: []const u8, text: []const u8) error{OutOfMemory}![]const u8 {
    if (std.mem.eql(u8, kind, "empty")) return "";
    var out: std.ArrayList(u8) = .empty;
    if (std.mem.eql(u8, kind, "long")) {
        const words = if (std.mem.trim(u8, text, " \n").len == 0) "Text" else text;
        while (out.items.len < 160) {
            if (out.items.len > 0) try out.append(arena, ' ');
            try out.appendSlice(arena, words);
        }
        // Long words break other things than many words do.
        try out.appendSlice(arena, " Donaudampfschifffahrtsgesellschaftskapitän");
        return out.items;
    }
    // Translations are about a third longer. The brackets show where a text is cut off or put together.
    try out.append(arena, '[');
    for (text) |c| {
        const plain = "aceinosuyzACEINOSUYZ";
        const accented = [_][]const u8{ "á", "ç", "é", "î", "ñ", "ö", "š", "ü", "ý", "ž", "Á", "Ç", "É", "Î", "Ñ", "Ö", "Š", "Ü", "Ý", "Ž" };
        if (std.mem.indexOfScalar(u8, plain, c)) |i| try out.appendSlice(arena, accented[i]) else try out.append(arena, c);
    }
    for (0..text.len / 3) |_| try out.appendSlice(arena, "·");
    try out.append(arena, ']');
    return out.items;
}

test "every text argument changes, and nothing else does" {
    const testing = std.testing;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const story: zbook.protocol.StoryInfo = .{ .id = "a--b", .title = "A", .name = "B", .args = &.{
        .{ .name = "label", .type = .text, .value = "Save" },
        .{ .name = "hint", .type = .text, .optional = true, .value = null },
        .{ .name = "back", .type = .text, .control = .color, .value = "#ffffff" },
        .{ .name = "count", .type = .integer, .value = "3" },
    } };
    const args: []const Setting = &.{ .{ .name = "count", .value = "4" }, .{ .name = "label", .value = "Send all" } };
    const accented = try apply(arena, "accented", story, args);
    try testing.expectEqual(3, accented.len);
    try testing.expectEqualStrings("4", accented[0].value.?);
    try testing.expectEqualStrings("[Šéñd áll··]", accented[1].value.?);
    try testing.expectEqual(null, accented[2].value);
    try testing.expect((try apply(arena, "long", story, &.{}))[0].value.?.len > 160);
    try testing.expectEqualStrings("", (try apply(arena, "empty", story, &.{}))[0].value.?);
    try testing.expectEqual(args.ptr, (try apply(arena, "as is", story, args)).ptr);
}
