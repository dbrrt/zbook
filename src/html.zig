//! Writes HTML. Text and attribute values are escaped; `Raw` is the only way around that.
const std = @import("std");

/// Markup or script that is written exactly as given. Never build one from untrusted input.
pub const Raw = struct { bytes: []const u8 };

pub fn raw(bytes: []const u8) Raw {
    return .{ .bytes = bytes };
}

pub const Html = struct {
    out: *std.Io.Writer,
    stack: [max_depth][]const u8 = undefined,
    depth: usize = 0,

    pub const max_depth = 256;
    pub const Error = std.Io.Writer.Error || error{
        /// `close` named a different element than the innermost open one.
        MismatchedTag,
        /// The document ended with elements still open.
        UnclosedElement,
        NestedTooDeeply,
        /// Escaping does not protect text in `script` and `style`; use `raw` there.
        TextInRawElement,
    };

    pub fn init(out: *std.Io.Writer) Html {
        return .{ .out = out };
    }

    /// Opens an element. `attrs` is a struct literal whose field names are written as they are:
    /// `.{ .class = "big", .disabled = true, .@"aria-label" = label }`.
    ///
    /// `null` and `false` leave an attribute out, `true` writes it without a value. In `aria-*` and
    /// `data-*` attributes, where the words matter, booleans are written as "true" and "false".
    /// Void elements such as `br` need no `close`.
    pub fn open(h: *Html, comptime tag: []const u8, attrs: anytype) Error!void {
        comptime checkName(tag);
        const is_void = comptime contains(&void_elements, tag);
        if (!is_void and h.depth == max_depth) return error.NestedTooDeeply;
        try h.out.writeAll("<" ++ tag);
        inline for (@typeInfo(@TypeOf(attrs)).@"struct".fields) |f| try h.attribute(f.name, @field(attrs, f.name));
        try h.out.writeByte('>');
        if (is_void) return;
        h.stack[h.depth] = tag;
        h.depth += 1;
    }

    pub fn close(h: *Html, comptime tag: []const u8) Error!void {
        comptime if (contains(&void_elements, tag)) @compileError("<" ++ tag ++ "> has no closing tag");
        if (h.depth == 0 or !std.mem.eql(u8, h.stack[h.depth - 1], tag)) return error.MismatchedTag;
        h.depth -= 1;
        try h.out.writeAll("</" ++ tag ++ ">");
    }

    /// An element that contains only text.
    pub fn element(h: *Html, comptime tag: []const u8, attrs: anytype, content: []const u8) Error!void {
        try h.open(tag, attrs);
        try h.text(content);
        try h.close(tag);
    }

    pub fn text(h: *Html, content: []const u8) Error!void {
        if (h.depth > 0) for ([_][]const u8{ "script", "style" }) |tag| {
            if (std.ascii.eqlIgnoreCase(h.stack[h.depth - 1], tag)) return error.TextInRawElement;
        };
        try escape(h.out, content);
    }

    pub fn print(h: *Html, comptime fmt: []const u8, args: anytype) Error!void {
        var buffer: [256]u8 = undefined;
        var escaping: Escaping = .{ .html = h, .interface = .{ .buffer = &buffer, .vtable = &.{ .drain = Escaping.drain } } };
        escaping.interface.print(fmt, args) catch return escaping.err orelse error.WriteFailed;
        escaping.interface.flush() catch return escaping.err orelse error.WriteFailed;
    }

    /// Writes markup without escaping it.
    pub fn markup(h: *Html, content: Raw) Error!void {
        try h.out.writeAll(content.bytes);
    }

    /// Reports elements that were never closed.
    pub fn finish(h: *Html) Error!void {
        if (h.depth != 0) return error.UnclosedElement;
    }

    fn attribute(h: *Html, comptime name: []const u8, value: anytype) Error!void {
        const T = @TypeOf(value);
        comptime checkName(name);
        switch (@typeInfo(T)) {
            .null => return,
            .optional => return if (value) |v| h.attribute(name, v),
            else => {},
        }
        if (T == Raw) return h.out.print(" {s}=\"{s}\"", .{ name, value.bytes });
        const runs_as_code = comptime std.ascii.startsWithIgnoreCase(name, "on") or std.ascii.eqlIgnoreCase(name, "srcdoc");
        if (runs_as_code) @compileError("the attribute \"" ++ name ++ "\" holds code, which escaping cannot make safe; pass zbook.raw(...)");
        switch (@typeInfo(T)) {
            .bool => {
                const spelled = comptime std.ascii.startsWithIgnoreCase(name, "aria-") or std.ascii.startsWithIgnoreCase(name, "data-");
                if (spelled) return h.out.print(" {s}=\"{}\"", .{ name, value });
                if (value) try h.out.writeAll(" " ++ name);
            },
            .int, .comptime_int, .float, .comptime_float => try h.out.print(" {s}=\"{d}\"", .{ name, value }),
            .@"enum", .enum_literal => try h.string(name, @tagName(value)),
            else => try h.string(name, value),
        }
    }

    fn string(h: *Html, comptime name: []const u8, value: []const u8) Error!void {
        const is_url = comptime contains(&url_attributes, name);
        try h.out.writeAll(" " ++ name ++ "=\"");
        try escape(h.out, if (is_url and runsScript(value)) blocked_url else value);
        try h.out.writeByte('"');
    }
};

/// Written in place of a URL that would run a script.
pub const blocked_url = "about:blank#blocked";

const void_elements = [_][]const u8{ "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr" };
const url_attributes = [_][]const u8{ "href", "src", "action", "formaction", "xlink:href", "data", "poster", "cite", "background" };

fn contains(comptime list: []const []const u8, comptime name: []const u8) bool {
    for (list) |item| if (std.ascii.eqlIgnoreCase(item, name)) return true;
    return false;
}

fn checkName(comptime name: []const u8) void {
    if (name.len == 0) @compileError("an HTML name cannot be empty");
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-_:.@", c) == null)
        @compileError("\"" ++ name ++ "\" is not an HTML name");
}

/// Browsers ignore leading control characters and any tab or newline in a URL, so this does too.
fn runsScript(url: []const u8) bool {
    var scheme: [16]u8 = undefined;
    var len: usize = 0;
    for (url, 0..) |c, i| {
        if (c == '\t' or c == '\n' or c == '\r' or (len == 0 and c <= ' ')) continue;
        if (c == ':') {
            const name = scheme[0..len];
            if (std.mem.eql(u8, name, "data")) return !std.ascii.startsWithIgnoreCase(url[i + 1 ..], "image/");
            return std.mem.eql(u8, name, "javascript") or std.mem.eql(u8, name, "vbscript");
        }
        if (len == scheme.len) return false;
        scheme[len] = std.ascii.toLower(c);
        len += 1;
    }
    return false;
}

pub fn escape(out: *std.Io.Writer, content: []const u8) std.Io.Writer.Error!void {
    var start: usize = 0;
    for (content, 0..) |c, i| {
        const entity = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&#39;",
            else => continue,
        };
        try out.writeAll(content[start..i]);
        try out.writeAll(entity);
        start = i + 1;
    }
    try out.writeAll(content[start..]);
}

/// Lets formatted output pass through `Html.text`.
const Escaping = struct {
    html: *Html,
    err: ?Html.Error = null,
    interface: std.Io.Writer,

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *Escaping = @alignCast(@fieldParentPtr("interface", w));
        try self.write(w.buffered());
        w.end = 0;
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            try self.write(bytes);
            n += bytes.len;
        }
        for (0..splat) |_| try self.write(data[data.len - 1]);
        return n + data[data.len - 1].len * splat;
    }

    fn write(self: *Escaping, bytes: []const u8) std.Io.Writer.Error!void {
        self.html.text(bytes) catch |e| {
            self.err = e;
            return error.WriteFailed;
        };
    }
};

const testing = std.testing;

fn expectHtml(expected: []const u8, comptime body: fn (*Html) anyerror!void) !void {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var h: Html = .init(&out.writer);
    try body(&h);
    try h.finish();
    try testing.expectEqualStrings(expected, out.written());
}

test "elements and attributes" {
    try expectHtml("<button class=\"big\" disabled tabindex=\"2\" type=\"submit\" aria-pressed=\"false\">Save</button><br>", struct {
        fn body(h: *Html) !void {
            const none: ?[]const u8 = null;
            try h.element("button", .{
                .class = "big",
                .id = none,
                .title = null,
                .disabled = true,
                .hidden = false,
                .tabindex = 2,
                .type = .submit,
                .@"aria-pressed" = false,
            }, "Save");
            try h.open("br", .{});
        }
    }.body);
}

test "hostile text and attributes are inert" {
    try expectHtml("<p title=\"&quot;&gt;&lt;script&gt;&#39;\">&lt;/p&gt;&lt;img src=x onerror=alert(1)&gt;&amp;amp; &lt;i&gt;7</p>", struct {
        fn body(h: *Html) !void {
            try h.open("p", .{ .title = "\"><script>'" });
            try h.text("</p><img src=x onerror=alert(1)>&amp;");
            try h.print(" {s}{d}", .{ "<i>", 7 });
            try h.close("p");
        }
    }.body);
}

test "script URLs are blocked" {
    for ([_][]const u8{
        "javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)", "\x01javascript:alert(1)",
        "vbscript:x",          "data:text/html,<b>",   "DATA:,x",
    }) |url| try testing.expect(runsScript(url));
    for ([_][]const u8{
        "/a:b", "https://example.com/javascript:x", "mailto:a@b.c", "data:image/png;base64,AA", "", "#javascript:x", "a?javascript:x",
    }) |url| try testing.expect(!runsScript(url));
    try expectHtml("<a href=\"" ++ blocked_url ++ "\">x</a>", struct {
        fn body(h: *Html) !void {
            try h.element("a", .{ .href = "javascript:alert(1)" }, "x");
        }
    }.body);
}

test "raw is written as given" {
    try expectHtml("<style>a>b{}</style><i onclick=\"go()\"></i>", struct {
        fn body(h: *Html) !void {
            try h.open("style", .{});
            try h.markup(raw("a>b{}"));
            try h.close("style");
            try h.element("i", .{ .onclick = raw("go()") }, "");
        }
    }.body);
}

test "structural mistakes are errors" {
    var out: std.Io.Writer.Discarding = .init(&.{});
    var h: Html = .init(&out.writer);
    try testing.expectError(error.MismatchedTag, h.close("p"));
    try h.open("p", .{});
    try testing.expectError(error.MismatchedTag, h.close("div"));
    try testing.expectError(error.UnclosedElement, h.finish());
    try h.open("script", .{});
    try testing.expectError(error.TextInRawElement, h.text("alert(1)"));
    try testing.expectError(error.TextInRawElement, h.print("{d}", .{1}));
}
