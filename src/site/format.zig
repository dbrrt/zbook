//! Lays out HTML for reading: one element to a line, indented, with text kept next to its tags.
const std = @import("std");

const void_elements = [_][]const u8{ "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr" };
/// Whitespace in these matters.
const verbatim = [_][]const u8{ "pre", "textarea", "script", "style" };

/// The result shows the same elements and text, but its whitespace is not the original's.
pub fn html(arena: std.mem.Allocator, source: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var depth: usize = 0;
    var at: usize = 0;
    // Whether the line so far is an opening tag, with or without text, that its closing tag can join.
    var joinable = false;
    while (at < source.len) {
        if (source[at] != '<') {
            const end = std.mem.indexOfScalarPos(u8, source, at, '<') orelse source.len;
            const text = std.mem.trim(u8, source[at..end], " \t\r\n");
            at = end;
            if (text.len == 0) continue;
            if (!joinable) try line(arena, &out, depth);
            try out.appendSlice(arena, text);
            continue;
        }
        const end = tagEnd(source, at);
        const tag = source[at..end];
        at = end;
        if (std.mem.startsWith(u8, tag, "</")) {
            depth -|= 1;
            if (!joinable) try line(arena, &out, depth);
            try out.appendSlice(arena, tag);
            joinable = false;
            continue;
        }
        try line(arena, &out, depth);
        try out.appendSlice(arena, tag);
        joinable = false;
        const name = tagName(tag);
        if (name.len == 0 or contains(&void_elements, name) or std.mem.endsWith(u8, tag, "/>")) continue;
        if (contains(&verbatim, name)) {
            const close = closing(source, at, name);
            try out.appendSlice(arena, source[at..close]);
            at = close;
            continue;
        }
        depth += 1;
        joinable = true;
    }
    return out.items;
}

/// Breaks lines too, but so that no two sources look the same: only between two tags that touch, or after
/// a line break of the source, which shows as "&#10;".
pub fn exact(arena: std.mem.Allocator, source: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var depth: usize = 0;
    var at: usize = 0;
    var last: enum { nothing, opening, tag, text } = .nothing;
    while (at < source.len) {
        if (source[at] != '<') {
            const end = std.mem.indexOfScalarPos(u8, source, at, '<') orelse source.len;
            for (source[at..end]) |c| {
                if (c == '\n') try out.appendSlice(arena, "&#10;\n") else try out.append(arena, c);
            }
            at = end;
            last = .text;
            continue;
        }
        const end = tagEnd(source, at);
        const tag = source[at..end];
        at = end;
        const closes = std.mem.startsWith(u8, tag, "</");
        if (closes) depth -|= 1;
        if (last == .tag or (last == .opening and !closes)) try line(arena, &out, depth);
        try out.appendSlice(arena, tag);
        last = .tag;
        const name = tagName(tag);
        if (closes or name.len == 0 or contains(&void_elements, name) or std.mem.endsWith(u8, tag, "/>")) continue;
        if (contains(&verbatim, name)) {
            const close = closing(source, at, name);
            try out.appendSlice(arena, source[at..close]);
            at = close;
            continue;
        }
        depth += 1;
        last = .opening;
    }
    return out.items;
}

fn line(arena: std.mem.Allocator, out: *std.ArrayList(u8), depth: usize) !void {
    if (out.items.len > 0) try out.append(arena, '\n');
    try out.appendNTimes(arena, ' ', depth * 2);
}

/// Just after the tag or comment that starts at `at`.
fn tagEnd(source: []const u8, at: usize) usize {
    if (std.mem.startsWith(u8, source[at..], "<!--"))
        return if (std.mem.indexOfPos(u8, source, at + 4, "-->")) |end| end + 3 else source.len;
    var quote: u8 = 0;
    for (source[at..], at..) |c, i| {
        if (quote != 0) {
            if (c == quote) quote = 0;
        } else if (c == '"' or c == '\'') quote = c else if (c == '>') return i + 1;
    }
    return source.len;
}

fn tagName(tag: []const u8) []const u8 {
    var end: usize = 1;
    while (end < tag.len and (std.ascii.isAlphanumeric(tag[end]) or tag[end] == '-')) end += 1;
    return tag[1..end];
}

fn closing(source: []const u8, from: usize, name: []const u8) usize {
    var at = from;
    while (std.mem.indexOfPos(u8, source, at, "</")) |start| : (at = start + 2) {
        if (std.ascii.startsWithIgnoreCase(source[start + 2 ..], name)) return tagEnd(source, start);
    }
    return source.len;
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |item| if (std.ascii.eqlIgnoreCase(item, name)) return true;
    return false;
}

test html {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const cases = [_][2][]const u8{
        .{ "", "" },
        .{ "text", "text" },
        .{ "<button title=\"a>b\">Save</button>", "<button title=\"a>b\">Save</button>" },
        .{ "<ul><li>One</li><li><b>Two</b> three</li></ul><br>", "<ul>\n  <li>One</li>\n  <li>\n    <b>Two</b>\n    three\n  </li>\n</ul>\n<br>" },
        .{ "<div><pre> a\n<i>b</i></pre></div>", "<div>\n  <pre> a\n<i>b</i></pre>\n</div>" },
        .{ "<!-- <p> --><p></p>", "<!-- <p> -->\n<p></p>" },
        .{ "</p><a href='", "</p>\n<a href='" },
        .{ "<script>if (a<b) x()", "<script>if (a<b) x()" },
    };
    for (cases) |case| try std.testing.expectEqualStrings(case[1], try html(state.allocator(), case[0]));
}

test exact {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const cases = [_][2][]const u8{
        .{ "", "" },
        .{ "<button>Save</button>", "<button>Save</button>" },
        .{ "<ul><li></li><li>a <b>c</b></li></ul>", "<ul>\n  <li></li>\n  <li>a <b>c</b>\n  </li>\n</ul>" },
        .{ "<ul>\n  <li></li></ul>", "<ul>&#10;\n  <li></li>\n</ul>" },
        .{ "<ul> <li></li></ul>", "<ul> <li></li>\n</ul>" },
        .{ "<div><pre>a\n<i>b</i></pre></div>", "<div>\n  <pre>a\n<i>b</i></pre>\n</div>" },
        .{ "</p><a href='", "</p>\n<a href='" },
    };
    for (cases) |case| try std.testing.expectEqualStrings(case[1], try exact(state.allocator(), case[0]));
}
