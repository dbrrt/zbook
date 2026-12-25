//! What the host and a renderer say to each other over the renderer's standard input and output.
//!
//! Each message is a frame: its length as a 32-bit little-endian integer, then that many bytes of
//! JSON. The host asks, the renderer answers each request once, in order. The first request is
//! `hello`. See docs/protocol.md.
const std = @import("std");

pub const version: u32 = 4;
pub const max_frame = 16 * 1024 * 1024;

pub const Request = union(enum) {
    hello: struct { version: u32 },
    list: struct {},
    render: struct { id: []const u8, args: []const Setting = &.{}, globals: []const Setting = &.{} },
};

pub const Response = union(enum) {
    hello: struct { version: u32 },
    index: Index,
    rendered: struct {
        html: []const u8,
        /// Settings the story did not use.
        refused: []const Refusal = &.{},
        /// Markup for the head of the page that this story alone needs.
        head: []const u8 = "",
    },
    failure: Failure,
};

pub const Index = struct {
    stories: []const StoryInfo,
    globals: []const Global = &.{},
    /// Markup for the head of every preview.
    head: []const u8 = "",
    /// A directory, relative to where the renderer runs, to serve under /assets/.
    assets: ?[]const u8 = null,
    /// A directory to serve from the root, for what zbook itself has no page at.
    public: ?[]const u8 = null,
    /// A directory of scripts and styles that the renderer made, to serve under /_client/.
    bundles: ?[]const u8 = null,
    brand: Brand = .{},
    /// Markdown files, which become pages of their own.
    pages: []const File = &.{},
    /// Files that descriptions and source code are read from.
    sources: []const File = &.{},
};

/// What the sidebar shows at the top.
pub const Brand = struct {
    name: []const u8 = "zbook",
    /// The path of an image in the assets.
    logo: ?[]const u8 = null,
};

pub const File = struct { path: []const u8, text: []const u8 };

pub const StoryInfo = struct {
    id: []const u8,
    title: []const u8,
    name: []const u8,
    tags: []const []const u8 = &.{},
    args: []const Arg = &.{},
    /// How to present it: `size`, such as "390x844", and `background`: "light", "dark", or "checkered".
    canvas: []const Setting = &.{},
    /// Browser events to log.
    actions: []const []const u8 = &.{ "click", "input", "submit" },
    /// What to do with it, and what should happen.
    steps: []const Step = &.{},
    screenshot: Screenshot = .{},
    /// Rules of accessibility that it breaks on purpose.
    ignored_rules: []const []const u8 = &.{},
    /// What the component is for, and what this story shows.
    about: []const u8 = "",
    description: []const u8 = "",
    /// Where the story is written. A renderer that leaves this out can give `origin`.
    source: ?Source = null,
    origin: ?Origin = null,
};

pub const Source = struct { path: []const u8, line: u32, code: []const u8 };

/// Lets zbook find a Zig story in `sources`, by the names Zig gives to files and types.
pub const Origin = struct { file: []const u8, declaration: []const u8, args: []const u8 };

/// One argument of a story, with the value the story gives it.
pub const Arg = struct {
    name: []const u8,
    type: Type,
    /// Whether it can have no value, which is written as null.
    optional: bool = false,
    value: ?[]const u8 = null,
    /// How to edit it, where its type alone does not say: `text` as a color or a date, a number on a slider.
    control: enum { usual, color, date, range } = .usual,
    /// For `range`.
    min: f64 = 0,
    max: f64 = 100,
    step: f64 = 1,
    /// Arguments of the same group are shown together, under this name.
    group: []const u8 = "",
    /// For `choice`: every value it can have. For `json`: a value of each kind, if it can be one of several.
    options: []const []const u8 = &.{},
    /// For `json`: what a new item starts as, if it is a list.
    item: ?[]const u8 = null,
    /// For `json`: what it starts as when it has no value.
    start: ?[]const u8 = null,
    /// For `unsupported`: what it is instead.
    note: []const u8 = "",
    description: []const u8 = "",
    /// Its type and default as the component's source has them.
    written: ?struct { type: []const u8, default: []const u8 = "" } = null,

    pub const Type = enum { boolean, integer, number, text, choice, json, unsupported };
};

/// A choice that applies to every story, such as a theme. The first option is the default.
pub const Global = struct { name: []const u8, options: []const []const u8 };

/// How `zbook test --screenshots` compares a story with its stored picture.
pub const Screenshot = struct {
    /// CSS selectors of what differs each time, such as a clock. It is covered.
    mask: []const []const u8 = &.{},
    /// How many of the pixels may differ.
    tolerance_percent: f32 = 0,
    skip: bool = false,
};

/// Something a person would do with a story, or see.
pub const Step = union(enum) {
    click: Element,
    /// Replaces what is in a text field, or chooses an option of a select.
    fill: struct { in: Element, text: []const u8 },
    /// Tells the element that has the focus about a key, such as "Escape". The page's scripts see it, but the
    /// browser does nothing by itself: Tab does not move the focus.
    press: []const u8,
    expect: struct { element: Element, is: State },
};

/// Which element is meant. Exactly one visible element has to match.
pub const Element = union(enum) {
    /// Its role and name, as a screen reader says them.
    role: struct { type: []const u8, name: ?[]const u8 = null },
    /// A field, by its label.
    label: []const u8,
    /// Its whole text.
    text: []const u8,
    /// A CSS selector, for what has no name.
    css: []const u8,
};

pub const State = union(enum) {
    visible,
    /// Also when it does not exist.
    hidden,
    focused,
    disabled,
    enabled,
    checked,
    unchecked,
    text: []const u8,
    contains: []const u8,
    value: []const u8,
    /// Without a value, the element must not have the attribute.
    attribute: struct { name: []const u8, value: ?[]const u8 = null },
};

pub const Setting = struct { name: []const u8, value: ?[]const u8 };

pub const Refusal = struct { name: []const u8, reason: []const u8 };

pub const Failure = struct {
    code: Code,
    message: []const u8,

    pub const Code = enum { version_mismatch, bad_request, unknown_story, render_failed };
};

pub fn encode(arena: std.mem.Allocator, message: anytype) error{ OutOfMemory, FrameTooLarge }![]u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    out.writer.writeAll(&.{ 0, 0, 0, 0 }) catch return error.OutOfMemory;
    std.json.Stringify.value(message, .{}, &out.writer) catch return error.OutOfMemory;
    const frame = out.written();
    if (frame.len - 4 > max_frame) return error.FrameTooLarge;
    std.mem.writeInt(u32, frame[0..4], @intCast(frame.len - 4), .little);
    return frame;
}

pub fn frameLength(header: *const [4]u8) error{ FrameTooLarge, MalformedFrame }!usize {
    const len = std.mem.readInt(u32, header, .little);
    if (len == 0) return error.MalformedFrame;
    if (len > max_frame) return error.FrameTooLarge;
    return len;
}

pub fn decode(comptime T: type, arena: std.mem.Allocator, payload: []const u8) error{ OutOfMemory, MalformedFrame }!T {
    return std.json.parseFromSliceLeaky(T, arena, payload, .{ .allocate = .alloc_always }) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.MalformedFrame,
    };
}

/// Returns null when the other side closed the stream between frames.
pub fn read(comptime T: type, arena: std.mem.Allocator, in: *std.Io.Reader) !?T {
    _ = in.peekByte() catch |e| return if (e == error.EndOfStream) null else e;
    var header: [4]u8 = undefined;
    try in.readSliceAll(&header);
    const payload = try arena.alloc(u8, try frameLength(&header));
    try in.readSliceAll(payload);
    return try decode(T, arena, payload);
}

const testing = std.testing;

test "messages survive a round trip" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const nasty = "<p>\"\\\n\u{1F600}\x00</p>\xff";
    const sent = [_]Response{
        .{ .hello = .{ .version = 7 } },
        .{ .index = .{ .stories = &.{.{ .id = "a--b", .title = "A", .name = "B", .args = &.{.{ .name = "x", .type = .choice, .options = &.{"y"} }} }} } },
        .{ .rendered = .{ .html = nasty, .refused = &.{.{ .name = "x", .reason = "y" }} } },
        .{ .failure = .{ .code = .unknown_story, .message = "no" } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    for (sent) |m| try bytes.appendSlice(arena, try encode(arena, m));
    var in: std.Io.Reader = .fixed(bytes.items);
    for (sent) |m| try testing.expectEqualDeep(m, (try read(Response, arena, &in)).?);
    try testing.expectEqual(null, try read(Response, arena, &in));
}

test "malformed and oversized frames are refused" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const cases = [_]struct { []const u8, anyerror }{
        .{ "\x00\x00\x00\x00", error.MalformedFrame },
        .{ "\x01\x00\x00\x00{", error.MalformedFrame },
        .{ "\x0c\x00\x00\x00{\"nope\":{}} ", error.MalformedFrame },
        .{ "\xff\xff\xff\xff", error.FrameTooLarge },
        .{ "\x05\x00", error.EndOfStream },
        .{ "\x05\x00\x00\x00{}", error.EndOfStream },
    };
    for (cases) |case| {
        var in: std.Io.Reader = .fixed(case[0]);
        try testing.expectError(case[1], read(Request, state.allocator(), &in));
    }
}
