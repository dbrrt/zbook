//! What a URL says about how to show a story: `arg.<name>=<value>` changes an argument, and
//! `null.<name>` empties an optional one.
const std = @import("std");
const protocol = @import("zbook").protocol;
const Setting = protocol.Setting;

pub const View = struct {
    /// Each name appears once.
    args: []const Setting = &.{},

    pub fn arg(v: View, name: []const u8) ?Setting {
        return find(v.args, name);
    }

    /// Reads a query string, as a form or `write` makes them. Parameters it does not know are dropped.
    pub fn parse(arena: std.mem.Allocator, query: []const u8) error{OutOfMemory}!View {
        var args: std.ArrayList(Setting) = .empty;
        // A form sends an emptied argument's text as well. Emptying it wins, wherever it stands.
        for ([_][]const u8{ "arg.", "null." }) |prefix| {
            var pairs = std.mem.tokenizeScalar(u8, query, '&');
            while (pairs.next()) |pair| {
                const equals = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
                const name = std.mem.cutPrefix(u8, try decode(arena, pair[0..equals]), prefix) orelse continue;
                const value = if (prefix[0] == 'a') try decode(arena, pair[@min(equals + 1, pair.len)..]) else null;
                for (args.items) |*a| {
                    if (!std.mem.eql(u8, a.name, name)) continue;
                    a.value = value;
                    break;
                } else try args.append(arena, .{ .name = name, .value = value });
            }
        }
        return .{ .args = args.items };
    }

    /// Leaves out what is the same as the story's own arguments, and puts the rest in their order.
    pub fn changes(v: View, arena: std.mem.Allocator, story: protocol.StoryInfo) error{OutOfMemory}!View {
        var args: std.ArrayList(Setting) = .empty;
        for (story.args) |own| if (v.arg(own.name)) |a| {
            const same = if (a.value) |x| if (own.value) |y| std.mem.eql(u8, x, y) else false else own.value == null and own.optional;
            if (!same) try args.append(arena, a);
        };
        // Kept, so that the preview can say that they do not exist.
        for (v.args) |a| {
            for (story.args) |own| {
                if (std.mem.eql(u8, own.name, a.name)) break;
            } else try args.append(arena, a);
        }
        return .{ .args = args.items };
    }

    /// Writes the query string, with a leading "?" unless it is empty.
    pub fn write(v: View, out: *std.Io.Writer) std.Io.Writer.Error!void {
        for (v.args, 0..) |a, i| {
            try out.writeAll(if (i == 0) "?" else "&");
            try out.writeAll(if (a.value == null) "null." else "arg.");
            try encode(out, a.name);
            try out.writeByte('=');
            try encode(out, a.value orelse "1");
        }
    }

    pub fn format(v: View, out: *std.Io.Writer) std.Io.Writer.Error!void {
        return v.write(out);
    }
};

fn find(settings: []const Setting, name: []const u8) ?Setting {
    for (settings) |s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

/// Decodes one name or value of a form. The result is valid UTF-8 with plain newlines.
fn decode(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    const bytes = try arena.dupe(u8, text);
    std.mem.replaceScalar(u8, bytes, '+', ' ');
    const plain = try std.mem.replaceOwned(u8, arena, std.Uri.percentDecodeInPlace(bytes), "\r\n", "\n");
    if (std.unicode.utf8ValidateSlice(plain)) return plain;
    return std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(plain)});
}

fn encode(out: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-_.~", c) != null) try out.writeByte(c) else try out.print("%{X:0>2}", .{c});
    }
}

const testing = std.testing;

const sample: protocol.StoryInfo = .{ .id = "a--b", .title = "A", .name = "B", .args = &.{
    .{ .name = "label", .type = .text, .value = "Save" },
    .{ .name = "on", .type = .boolean, .value = "false" },
    .{ .name = "sub", .type = .text, .value = null, .optional = true },
    .{ .name = "limit", .type = .integer, .value = "7", .optional = true },
} };

test "a form becomes the shortest link, which reads back the same" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const cases = [_][2][]const u8{
        .{ "", "" },
        .{ "arg.label=Save&arg.on=false&arg.sub=&null.sub=1&arg.limit=7", "" },
        .{ "arg.on=false&arg.on=true&arg.label=a+b%26%3D", "?arg.label=a%20b%26%3D&arg.on=true" },
        .{ "null.limit=1&arg.limit=7", "?null.limit=1" },
        .{ "arg.sub=", "?arg.sub=" },
        .{ "arg.label=1%0D%0A2", "?arg.label=1%0A2" },
        .{ "arg.label=%FF%zz", "?arg.label=%EF%BF%BD%25zz" },
        .{ "arg.gone=x&utm=1&arg.on", "?arg.on=&arg.gone=x" },
        .{ "arg.label=\u{e9}", "?arg.label=%C3%A9" },
    };
    for (cases) |case| {
        const view = try (try View.parse(arena, case[0])).changes(arena, sample);
        const link = try std.fmt.allocPrint(arena, "{f}", .{view});
        try testing.expectEqualStrings(case[1], link);
        const again = try (try View.parse(arena, std.mem.trimStart(u8, link, "?"))).changes(arena, sample);
        try testing.expectEqualDeep(view, again);
    }
}
