//! Writes Markdown as HTML: the common constructs, tables, and stories. HTML in the text is shown, not
//! used. A story is a line of its own: `{{story forms-button--primary?arg.label=Go}}`, and
//! `[a link](story:forms-button--primary)` leads to one.
const std = @import("std");
const zbook = @import("zbook");
const Html = zbook.Html;

/// Writes what only the page around the text can: a story in a frame, and addresses.
pub const Host = struct {
    context: *const anyopaque,
    embed: *const fn (*const anyopaque, *Html, reference: []const u8) Html.Error!void,
    /// Turns "story:<id>", "page:<name>", and "/assets/..." into addresses. Others come back unchanged.
    address: *const fn (*const anyopaque, target: []const u8) Html.Error![]const u8,
};

const Writer = struct {
    arena: std.mem.Allocator,
    h: *Html,
    host: Host,

    const Error = Html.Error || error{OutOfMemory};

    fn blocks(w: Writer, lines: []const []const u8) Error!void {
        var i: usize = 0;
        while (i < lines.len) {
            const line = std.mem.trimStart(u8, lines[i], " ");
            const indent = lines[i].len - line.len;
            if (line.len == 0) {
                i += 1;
            } else if (fence(line)) |mark| {
                var end = i + 1;
                while (end < lines.len and !isClosing(lines[end], mark)) end += 1;
                try w.h.open("pre", .{ .tabindex = 0 });
                const language = std.mem.trim(u8, line[mark.len..], " ");
                try w.h.open("code", .{ .@"data-language" = if (language.len > 0) language else null });
                for (lines[i + 1 .. end]) |code| {
                    try w.h.text(code[@min(indent, code.len - std.mem.trimStart(u8, code, " ").len)..]);
                    try w.h.text("\n");
                }
                try w.h.close("code");
                try w.h.close("pre");
                i = @min(end + 1, lines.len);
            } else if (heading(line)) |level| {
                try w.title(level, std.mem.trim(u8, std.mem.trimEnd(u8, line[level..], "# "), " "));
                i += 1;
            } else if (isRule(line)) {
                try w.h.open("hr", .{});
                i += 1;
            } else if (reference(line)) |story| {
                try w.host.embed(w.host.context, w.h, story);
                i += 1;
            } else if (line[0] == '>') {
                var inner: std.ArrayList([]const u8) = .empty;
                while (i < lines.len) : (i += 1) {
                    const quoted = std.mem.trimStart(u8, lines[i], " ");
                    if (quoted.len == 0 or quoted[0] != '>') break;
                    try inner.append(w.arena, if (std.mem.startsWith(u8, quoted, "> ")) quoted[2..] else quoted[1..]);
                }
                try w.h.open("blockquote", .{});
                try w.blocks(inner.items);
                try w.h.close("blockquote");
            } else if (item(lines[i]) != null) {
                i = try w.list(lines, i);
            } else if (i + 1 < lines.len and std.mem.indexOfScalar(u8, line, '|') != null and isDivider(lines[i + 1])) {
                i = try w.table(lines, i);
            } else {
                const start = i;
                i += 1;
                while (i < lines.len and !startsBlock(lines[i])) i += 1;
                try w.h.open("p", .{});
                try w.inlines(try std.mem.join(w.arena, "\n", lines[start..i]));
                try w.h.close("p");
            }
        }
    }

    fn title(w: Writer, level: usize, text: []const u8) Error!void {
        const id = try slug(w.arena, text);
        inline for (.{ "h1", "h2", "h3", "h4", "h5", "h6" }, 1..) |tag, n| if (n == level) {
            try w.h.open(tag, .{ .id = if (id.len > 0) id else null });
            try w.inlines(text);
            try w.h.close(tag);
        };
    }

    fn list(w: Writer, lines: []const []const u8, start: usize) Error!usize {
        const first = item(lines[start]).?;
        if (first.number) |n| try w.h.open("ol", .{ .start = if (n == 1) null else @as(?u32, n) }) else try w.h.open("ul", .{});
        var i = start;
        while (i < lines.len) {
            const own = item(lines[i]) orelse break;
            if (own.indent < first.indent or (own.number == null) != (first.number == null)) break;
            var inner: std.ArrayList([]const u8) = .empty;
            try inner.append(w.arena, lines[i][own.text..]);
            i += 1;
            var loose = false;
            while (i < lines.len) : (i += 1) {
                const trimmed = std.mem.trimStart(u8, lines[i], " ");
                const indent = lines[i].len - trimmed.len;
                if (trimmed.len == 0) {
                    // A blank line belongs to the item only if more of the item follows.
                    const next = if (i + 1 < lines.len) lines[i + 1] else "";
                    if (next.len - std.mem.trimStart(u8, next, " ").len < own.text or std.mem.trim(u8, next, " ").len == 0) break;
                    loose = true;
                } else if (indent < own.text and (item(lines[i]) != null or startsBlock(lines[i]))) break;
                try inner.append(w.arena, lines[i][@min(indent, own.text)..]);
            }
            try w.h.open("li", .{});
            var text: usize = 1;
            while (text < inner.items.len and !startsBlock(inner.items[text])) text += 1;
            if (loose or startsBlock(inner.items[0])) try w.blocks(inner.items) else {
                try w.inlines(try std.mem.join(w.arena, "\n", inner.items[0..text]));
                try w.blocks(inner.items[text..]);
            }
            try w.h.close("li");
            // Blank lines between items do not end the list.
            var next = i;
            while (next < lines.len and std.mem.trim(u8, lines[next], " ").len == 0) next += 1;
            if (next < lines.len and item(lines[next]) != null) i = next;
        }
        if (first.number != null) try w.h.close("ol") else try w.h.close("ul");
        return i;
    }

    fn table(w: Writer, lines: []const []const u8, start: usize) Error!usize {
        try w.h.open("table", .{});
        try w.h.open("thead", .{});
        const columns = try w.row(lines[start], true, null);
        try w.h.close("thead");
        try w.h.open("tbody", .{});
        var i = start + 2;
        while (i < lines.len and std.mem.indexOfScalar(u8, lines[i], '|') != null) : (i += 1) _ = try w.row(lines[i], false, columns);
        try w.h.close("tbody");
        try w.h.close("table");
        return i;
    }

    /// Fills or cuts to `columns`, and returns how many there were.
    fn row(w: Writer, line: []const u8, head: bool, columns: ?usize) Error!usize {
        var text = std.mem.trim(u8, line, " ");
        if (std.mem.startsWith(u8, text, "|")) text = text[1..];
        if (std.mem.endsWith(u8, text, "|") and !std.mem.endsWith(u8, text, "\\|")) text = text[0 .. text.len - 1];
        try w.h.open("tr", .{});
        var n: usize = 0;
        var at: usize = 0;
        while (at <= text.len and n < (columns orelse 64)) : (n += 1) {
            var end = at;
            var in_code = false;
            while (end < text.len) : (end += 1) {
                if (text[end] == '\\') end += 1 else if (text[end] == '`') in_code = !in_code else if (text[end] == '|' and !in_code) break;
            }
            end = @min(end, text.len);
            const cell = std.mem.trim(u8, text[at..end], " ");
            if (head) try w.h.open("th", .{ .scope = "col" }) else try w.h.open("td", .{});
            try w.inlines(cell);
            if (head) try w.h.close("th") else try w.h.close("td");
            at = end + 1;
        }
        if (columns) |all| for (n..@max(n, all)) |_| try w.h.element("td", .{}, "");
        try w.h.close("tr");
        return n;
    }

    fn inlines(w: Writer, text: []const u8) Error!void {
        var plain: usize = 0;
        var i: usize = 0;
        while (i < text.len) {
            const at = i;
            switch (text[i]) {
                '\\' => if (i + 1 < text.len and std.ascii.isPrint(text[i + 1]) and !std.ascii.isAlphanumeric(text[i + 1]) and text[i + 1] != ' ') {
                    try w.h.text(text[plain..at]);
                    plain = i + 1;
                    i += 2;
                    continue;
                },
                '`' => {
                    const ticks = run(text, i);
                    if (closingRun(text, i + ticks, ticks)) |end| {
                        try w.h.text(text[plain..at]);
                        const code = text[i + ticks .. end];
                        const padded = code.len > 2 and code[0] == ' ' and code[code.len - 1] == ' ';
                        try w.h.element("code", .{}, if (padded) code[1 .. code.len - 1] else code);
                        i = end + ticks;
                        plain = i;
                        continue;
                    }
                    i += ticks;
                    continue;
                },
                '*', '_' => {
                    const strong = run(text, i) >= 2;
                    const width: usize = if (strong) 2 else 1;
                    if (emphasisEnd(text, i, width)) |end| {
                        try w.h.text(text[plain..at]);
                        if (strong) try w.h.open("strong", .{}) else try w.h.open("em", .{});
                        try w.inlines(text[i + width .. end]);
                        if (strong) try w.h.close("strong") else try w.h.close("em");
                        i = end + width;
                        plain = i;
                        continue;
                    }
                    i += run(text, i);
                    continue;
                },
                '!', '[' => if (link(text, i)) |found| {
                    try w.h.text(text[plain..at]);
                    const target = try w.host.address(w.host.context, found.target);
                    if (text[i] == '!') {
                        try w.h.open("img", .{ .src = target, .alt = found.text });
                    } else {
                        try w.h.open("a", .{ .href = target });
                        try w.inlines(found.text);
                        try w.h.close("a");
                    }
                    i = found.end;
                    plain = i;
                    continue;
                },
                '<' => if (std.mem.indexOfScalarPos(u8, text, i, '>')) |end| {
                    const target = text[i + 1 .. end];
                    if ((std.mem.startsWith(u8, target, "https://") or std.mem.startsWith(u8, target, "http://")) and std.mem.indexOfAny(u8, target, " \n") == null) {
                        try w.h.text(text[plain..at]);
                        try w.h.element("a", .{ .href = target }, target);
                        i = end + 1;
                        plain = i;
                        continue;
                    }
                },
                '\n' => if (std.mem.endsWith(u8, text[plain..at], "  ")) {
                    try w.h.text(text[plain .. at - 2]);
                    try w.h.open("br", .{});
                    plain = at;
                },
                else => {},
            }
            i += 1;
        }
        try w.h.text(text[plain..]);
    }
};

pub fn write(arena: std.mem.Allocator, h: *Html, text: []const u8, host: Host) (Html.Error || error{OutOfMemory})!void {
    try (Writer{ .arena = arena, .h = h, .host = host }).blocks(try split(arena, text));
}

fn split(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var rest = std.mem.splitScalar(u8, text, '\n');
    while (rest.next()) |line| try lines.append(arena, try std.mem.replaceOwned(u8, arena, std.mem.trimEnd(u8, line, "\r"), "\t", "    "));
    return lines.items;
}

/// The first top heading, or null.
pub fn heading1(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "# ")) return std.mem.trim(u8, line[2..], " \r");
    return null;
}

/// Goes through every story that the text shows or links to.
pub const References = struct {
    text: []const u8,
    at: usize = 0,

    pub fn next(r: *References) ?[]const u8 {
        while (r.at < r.text.len) {
            const line_end = std.mem.indexOfScalarPos(u8, r.text, r.at, '\n') orelse r.text.len;
            const start = r.at;
            if (reference(std.mem.trim(u8, r.text[start..line_end], " \r"))) |story| {
                r.at = line_end + 1;
                return story;
            }
            if (std.mem.indexOfPos(u8, r.text[0..line_end], start, "](story:")) |found| {
                const from = found + "](story:".len;
                const end = std.mem.indexOfAnyPos(u8, r.text[0..line_end], from, ") ") orelse line_end;
                r.at = end;
                return r.text[from..end];
            }
            r.at = line_end + 1;
        }
        return null;
    }
};

fn reference(line: []const u8) ?[]const u8 {
    const inner = std.mem.cutSuffix(u8, std.mem.cutPrefix(u8, std.mem.trimEnd(u8, line, " "), "{{story ") orelse return null, "}}") orelse return null;
    return std.mem.trim(u8, inner, " ");
}

fn fence(line: []const u8) ?[]const u8 {
    if (line[0] != '`' and line[0] != '~') return null;
    const n = run(line, 0);
    return if (n >= 3) line[0..n] else null;
}

fn isClosing(line: []const u8, mark: []const u8) bool {
    const trimmed = std.mem.trim(u8, line, " ");
    return trimmed.len >= mark.len and trimmed[0] == mark[0] and run(trimmed, 0) == trimmed.len;
}

fn heading(line: []const u8) ?usize {
    if (line[0] != '#') return null;
    const n = run(line, 0);
    return if (n <= 6 and (n == line.len or line[n] == ' ')) n else null;
}

fn isRule(line: []const u8) bool {
    if (std.mem.indexOfScalar(u8, "-*_", line[0]) == null) return false;
    var n: usize = 0;
    for (line) |c| if (c == line[0]) {
        n += 1;
    } else if (c != ' ') return false;
    return n >= 3;
}

const Item = struct { indent: usize, text: usize, number: ?u32 };

fn item(line: []const u8) ?Item {
    const indent = line.len - std.mem.trimStart(u8, line, " ").len;
    const rest = line[indent..];
    if (rest.len == 0 or isRule(rest)) return null;
    var marker: usize = 0;
    var number: ?u32 = null;
    if (std.mem.indexOfScalar(u8, "-*+", rest[0]) != null) marker = 1 else {
        while (marker < rest.len and std.ascii.isDigit(rest[marker])) marker += 1;
        if (marker == 0 or marker == rest.len or (rest[marker] != '.' and rest[marker] != ')')) return null;
        number = std.fmt.parseInt(u32, rest[0..marker], 10) catch return null;
        marker += 1;
    }
    if (marker == rest.len or rest[marker] != ' ') return null;
    return .{ .indent = indent, .text = indent + marker + 1, .number = number };
}

fn isDivider(line: []const u8) bool {
    return std.mem.indexOfScalar(u8, line, '-') != null and std.mem.indexOfNone(u8, line, "|-: ") == null;
}

/// Whether a line ends the paragraph before it.
fn startsBlock(line: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, line, " ");
    if (trimmed.len == 0) return true;
    return fence(trimmed) != null or heading(trimmed) != null or isRule(trimmed) or reference(trimmed) != null or trimmed[0] == '>' or item(line) != null;
}

/// How often the character at `at` repeats.
fn run(text: []const u8, at: usize) usize {
    var end = at;
    while (end < text.len and text[end] == text[at]) end += 1;
    return end - at;
}

fn closingRun(text: []const u8, from: usize, width: usize) ?usize {
    var at = from;
    while (std.mem.indexOfScalarPos(u8, text, at, '`')) |tick| {
        const n = run(text, tick);
        if (n == width) return tick;
        at = tick + n;
    }
    return null;
}

fn emphasisEnd(text: []const u8, at: usize, width: usize) ?usize {
    const c = text[at];
    const from = at + width;
    if (from >= text.len or std.ascii.isWhitespace(text[from])) return null;
    // snake_case is not emphasis.
    if (c == '_' and at > 0 and std.ascii.isAlphanumeric(text[at - 1])) return null;
    var i = from;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\') {
            i += 1;
        } else if (text[i] == '`') {
            const n = run(text, i);
            i = (closingRun(text, i + n, n) orelse i) + n - 1;
        } else if (text[i] == c) {
            const n = run(text, i);
            const closes = !std.ascii.isWhitespace(text[i - 1]) and (c != '_' or i + n == text.len or !std.ascii.isAlphanumeric(text[i + n]));
            if (closes and (n == width or n >= 3)) return i + n - width;
            i += n - 1;
        }
    }
    return null;
}

fn link(text: []const u8, at: usize) ?struct { text: []const u8, target: []const u8, end: usize } {
    const open = if (text[at] == '!') at + 1 else at;
    if (open >= text.len or text[open] != '[') return null;
    var depth: usize = 0;
    var i = open;
    const close = while (i < text.len) : (i += 1) switch (text[i]) {
        '\\' => i += 1,
        '[' => depth += 1,
        ']' => {
            depth -= 1;
            if (depth == 0) break i;
        },
        else => {},
    } else return null;
    if (close + 1 >= text.len or text[close + 1] != '(') return null;
    const end = std.mem.indexOfScalarPos(u8, text, close + 2, ')') orelse return null;
    var parts = std.mem.tokenizeAny(u8, text[close + 2 .. end], " \n");
    return .{ .text = text[open + 1 .. close], .target = parts.next() orelse "", .end = end + 1 };
}

pub fn slug(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c >= 0x80) try out.append(arena, std.ascii.toLower(c)) else if (out.items.len > 0 and out.items[out.items.len - 1] != '-') try out.append(arena, '-');
    }
    return std.mem.trimEnd(u8, out.items, "-");
}

const testing = std.testing;

const test_host: Host = .{ .context = undefined, .embed = &struct {
    fn embed(_: *const anyopaque, h: *Html, story: []const u8) Html.Error!void {
        try h.element("x-story", .{}, story);
    }
}.embed, .address = &struct {
    fn address(_: *const anyopaque, target: []const u8) Html.Error![]const u8 {
        return target;
    }
}.address };

test write {
    const cases = [_][2][]const u8{
        .{ "# Hi *there*\n\nOne\ntwo  \nthree", "<h1 id=\"hi-there\">Hi <em>there</em></h1><p>One\ntwo<br>\nthree</p>" },
        .{ "a **b `*c*`** _d_ snake_case_here 2 * 3 * 4", "<p>a <strong>b <code>*c*</code></strong> <em>d</em> snake_case_here 2 * 3 * 4</p>" },
        .{ "- a\n- b\n  - c\n\n1. x\n2. y", "<ul><li>a</li><li>b<ul><li>c</li></ul></li></ul><ol><li>x</li><li>y</li></ol>" },
        .{ "- a\n\n  b\n- c", "<ul><li><p>a</p><p>b</p></li><li>c</li></ul>" },
        .{ "```zig\nconst a = \"<b>\";\n\n# no\n```\nafter", "<pre tabindex=\"0\"><code data-language=\"zig\">const a = &quot;&lt;b&gt;&quot;;\n\n# no\n</code></pre><p>after</p>" },
        .{ "> q\n> - r", "<blockquote><p>q</p><ul><li>r</li></ul></blockquote>" },
        .{ "| a | b |\n|---|:-:|\n| `x|y` | 2 | 3 |\n| 1 |", "<table><thead><tr><th scope=\"col\">a</th><th scope=\"col\">b</th></tr></thead><tbody><tr><td><code>x|y</code></td><td>2</td></tr><tr><td>1</td><td></td></tr></tbody></table>" },
        .{ "[a *b*](https://x.y) ![i](/assets/i.png) <https://z.w>", "<p><a href=\"https://x.y\">a <em>b</em></a> <img src=\"/assets/i.png\" alt=\"i\"> <a href=\"https://z.w\">https://z.w</a></p>" },
        .{ "<script>alert(1)</script> [x](javascript:alert(1))", "<p>&lt;script&gt;alert(1)&lt;/script&gt; <a href=\"about:blank#blocked\">x</a>)</p>" },
        .{ "a\n{{story b--c?arg.x=1}}\n---\n\\*no\\*", "<p>a</p><x-story>b--c?arg.x=1</x-story><hr><p>*no*</p>" },
        .{ "", "" },
        .{ "[", "<p>[</p>" },
        .{ "**", "<p>**</p>" },
        .{ "`", "<p>`</p>" },
        .{ "***a***", "<p><strong><em>a</em></strong></p>" },
    };
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    for (cases) |case| {
        var out: std.Io.Writer.Allocating = .init(state.allocator());
        var h: Html = .init(&out.writer);
        try write(state.allocator(), &h, case[0], test_host);
        try h.finish();
        try testing.expectEqualStrings(case[1], out.written());
    }
}

test "any text can be written" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var random: std.Random.DefaultPrng = .init(7);
    const pieces = [_][]const u8{ "*", "_", "`", "[", "]", "(", ")", "!", "\\", "<", ">", "\n", "  ", "a", "|", "-", "#", "1. ", "- ", "```", "{{story x}}", "\xff" };
    for (0..3000) |_| {
        _ = state.reset(.retain_capacity);
        var text: std.ArrayList(u8) = .empty;
        for (0..random.random().uintLessThan(usize, 24)) |_| try text.appendSlice(state.allocator(), pieces[random.random().uintLessThan(usize, pieces.len)]);
        var out: std.Io.Writer.Allocating = .init(state.allocator());
        var h: Html = .init(&out.writer);
        write(state.allocator(), &h, text.items, test_host) catch |e| {
            std.debug.print("{t} for \"{f}\"\n", .{ e, std.zig.fmtString(text.items) });
            return e;
        };
        try h.finish();
    }
}

test References {
    var r: References = .{ .text = "x [a](story:a--b) and [c](story:c--d?x=1)\n{{story e--f}}\n{{ story }}" };
    for ([_][]const u8{ "a--b", "c--d?x=1", "e--f" }) |expected| try testing.expectEqualStrings(expected, r.next().?);
    try testing.expectEqual(null, r.next());
}
