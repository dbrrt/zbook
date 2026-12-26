//! What a URL says about how to show a story: `arg.<name>=<value>` changes an argument, and
//! `null.<name>` empties an optional one. `global.<name>=<option>` applies to every story, and
//! `view.<tool>=<option>` to how it is shown.
const std = @import("std");
const protocol = @import("zbook").protocol;
const canvas = @import("canvas.zig");
const Setting = protocol.Setting;

pub const View = struct {
    /// Each name appears once.
    args: []const Setting = &.{},
    globals: []const Setting = &.{},
    /// Only tools that exist, with values they accept.
    tools: []const Setting = &.{},

    pub fn tool(v: View, name: []const u8) ?[]const u8 {
        return if (find(v.tools, name)) |t| t.value else null;
    }

    pub fn global(v: View, name: []const u8) ?[]const u8 {
        return if (find(v.globals, name)) |g| g.value else null;
    }

    pub fn arg(v: View, name: []const u8) ?Setting {
        return find(v.args, name);
    }

    /// Reads a query string, as a form or `write` makes them. Parameters it does not know are dropped.
    pub fn parse(arena: std.mem.Allocator, query: []const u8) error{OutOfMemory}!View {
        var args: std.ArrayList(Setting) = .empty;
        var globals: std.ArrayList(Setting) = .empty;
        var tools: std.ArrayList(Setting) = .empty;
        // A form sends an emptied argument's text as well. Emptying it wins, wherever it stands.
        for ([_][]const u8{ "arg.", "null.", "global.", "view." }) |prefix| {
            const list = switch (prefix[0]) {
                'g' => &globals,
                'v' => &tools,
                else => &args,
            };
            var pairs = std.mem.tokenizeScalar(u8, query, '&');
            while (pairs.next()) |item| {
                const equals = std.mem.indexOfScalar(u8, item, '=') orelse item.len;
                const name = std.mem.cutPrefix(u8, try decode(arena, item[0..equals]), prefix) orelse continue;
                const value = if (prefix[0] == 'n') null else try decode(arena, item[@min(equals + 1, item.len)..]);
                for (list.items) |*known| {
                    if (!std.mem.eql(u8, known.name, name)) continue;
                    known.value = value;
                    break;
                } else try list.append(arena, .{ .name = name, .value = value });
            }
        }
        return .{ .args = args.items, .globals = globals.items, .tools = try usable(arena, tools.items) };
    }

    fn usable(arena: std.mem.Allocator, asked: []const Setting) error{OutOfMemory}![]const Setting {
        var tools: std.ArrayList(Setting) = .empty;
        for (canvas.tools) |t| if (find(asked, t.name)) |a| if (canvas.accepts(t, a.value.?)) try tools.append(arena, a);
        return tools.items;
    }

    /// Leaves out what is the same as the story's own arguments and the globals' defaults, and puts the
    /// rest in their order.
    pub fn changes(v: View, arena: std.mem.Allocator, story: protocol.StoryInfo, known: []const protocol.Global) error{OutOfMemory}!View {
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
        var globals: std.ArrayList(Setting) = .empty;
        try globals.appendSlice(arena, (try v.shared(arena, known)).globals);
        for (v.globals) |g| {
            for (known) |k| {
                if (std.mem.eql(u8, k.name, g.name)) break;
            } else try globals.append(arena, g);
        }
        var tools: std.ArrayList(Setting) = .empty;
        for (canvas.tools) |t| if (v.tool(t.name)) |value| {
            if (!std.mem.eql(u8, value, canvas.default(t, story.canvas))) try tools.append(arena, .{ .name = t.name, .value = value });
        };
        return .{ .args = args.items, .globals = globals.items, .tools = tools.items };
    }

    /// The part that moves along to other stories.
    pub fn shared(v: View, arena: std.mem.Allocator, known: []const protocol.Global) error{OutOfMemory}!View {
        var globals: std.ArrayList(Setting) = .empty;
        for (known) |k| if (v.global(k.name)) |value| {
            if (!std.mem.eql(u8, value, k.options[0])) try globals.append(arena, .{ .name = k.name, .value = value });
        };
        return .{ .globals = globals.items, .tools = v.tools };
    }

    /// Writes the query string, with a leading "?" unless it is empty.
    pub fn write(v: View, out: *std.Io.Writer) std.Io.Writer.Error!void {
        var separator: u8 = '?';
        for (v.args) |a| try pair(out, &separator, if (a.value == null) "null." else "arg.", a.name, a.value orelse "1");
        for (v.globals) |g| try pair(out, &separator, "global.", g.name, g.value orelse "");
        for (v.tools) |t| try pair(out, &separator, "view.", t.name, t.value orelse "");
    }

    pub fn format(v: View, out: *std.Io.Writer) std.Io.Writer.Error!void {
        return v.write(out);
    }
};

fn pair(out: *std.Io.Writer, separator: *u8, prefix: []const u8, name: []const u8, value: []const u8) std.Io.Writer.Error!void {
    try out.writeByte(separator.*);
    separator.* = '&';
    try out.writeAll(prefix);
    try encode(out, name);
    try out.writeByte('=');
    try encode(out, value);
}

/// The last value of a plain parameter, such as the search text.
pub fn parameter(arena: std.mem.Allocator, query: []const u8, name: []const u8) error{OutOfMemory}!?[]const u8 {
    var found: ?[]const u8 = null;
    var pairs = std.mem.tokenizeScalar(u8, query, '&');
    while (pairs.next()) |item| if (std.mem.cutPrefix(u8, item, name)) |rest| if (rest.len > 0 and rest[0] == '=') {
        found = try decode(arena, rest[1..]);
    };
    return found;
}

fn find(settings: []const Setting, name: []const u8) ?Setting {
    for (settings) |s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

/// Decodes one name or value of a form. The result is valid UTF-8 with plain newlines.
/// Every value of a parameter that can stand more than once.
pub fn parameters(arena: std.mem.Allocator, query: []const u8, name: []const u8) error{OutOfMemory}![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var pairs = std.mem.tokenizeScalar(u8, query, '&');
    while (pairs.next()) |item| if (std.mem.cutPrefix(u8, item, name)) |rest| if (rest.len > 0 and rest[0] == '=') try list.append(arena, try decode(arena, rest[1..]));
    return list.items;
}

fn decode(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    const bytes = try arena.dupe(u8, text);
    std.mem.replaceScalar(u8, bytes, '+', ' ');
    const plain = try std.mem.replaceOwned(u8, arena, std.Uri.percentDecodeInPlace(bytes), "\r\n", "\n");
    if (std.unicode.utf8ValidateSlice(plain)) return plain;
    return std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(plain)});
}

pub fn encode(out: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-_.~", c) != null) try out.writeByte(c) else try out.print("%{X:0>2}", .{c});
    }
}

const testing = std.testing;

const sample: protocol.StoryInfo = .{ .canvas = &.{.{ .name = "size", .value = "390x844" }}, .id = "a--b", .title = "A", .name = "B", .args = &.{
    .{ .name = "label", .type = .text, .value = "Save" },
    .{ .name = "on", .type = .boolean, .value = "false" },
    .{ .name = "sub", .type = .text, .value = null, .optional = true },
    .{ .name = "limit", .type = .integer, .value = "7", .optional = true },
} };

const themes = [_]protocol.Global{ .{ .name = "theme", .options = &.{ "light", "dark" } }, .{ .name = "locale", .options = &.{ "en", "fr" } } };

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
        .{ "global.locale=en&global.theme=dark&arg.on=true", "?arg.on=true&global.theme=dark" },
        .{ "global.gone=x&global.locale=fr", "?global.locale=fr&global.gone=x" },
        .{ "view.size=390x844&view.zoom=100&view.background=dark&view.nope=1", "?view.background=dark" },
        .{ "view.zoom=50&view.size=full", "?view.size=full&view.zoom=50" },
        .{ "view.size=500x600&view.zoom=51", "?view.size=500x600" },
        .{ "arg.label=\u{e9}", "?arg.label=%C3%A9" },
    };
    for (cases) |case| {
        const view = try (try View.parse(arena, case[0])).changes(arena, sample, &themes);
        const link = try std.fmt.allocPrint(arena, "{f}", .{view});
        try testing.expectEqualStrings(case[1], link);
        const again = try (try View.parse(arena, std.mem.trimStart(u8, link, "?"))).changes(arena, sample, &themes);
        try testing.expectEqualDeep(view, again);
    }
}
