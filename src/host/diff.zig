//! Shows what changed between two texts, line by line, with some lines around each change.
const std = @import("std");

const around = 3;
/// More than this many comparisons would take noticeably long; the texts are then shown one after the other.
const max_cells = 4_000_000;
const max_lines = 80;

const Line = struct { kind: enum { same, removed, added }, text: []const u8 };

/// The result lives in `arena`, and is empty when the texts are equal.
pub fn lines(arena: std.mem.Allocator, before: []const u8, after: []const u8) error{OutOfMemory}![]const u8 {
    if (std.mem.eql(u8, before, after)) return "";
    const all = try compare(arena, try split(arena, before), try split(arena, after));
    const shown = try arena.alloc(bool, all.len);
    @memset(shown, false);
    for (all, 0..) |l, i| if (l.kind != .same) @memset(shown[i -| around..@min(all.len, i + around + 1)], true);

    var out: std.ArrayList(u8) = .empty;
    var count: usize = 0;
    var skipped = false;
    for (all, shown) |l, show| {
        if (!show) {
            skipped = true;
            continue;
        }
        if (count >= max_lines) {
            try out.appendSlice(arena, "  (more changes follow)\n");
            break;
        }
        if (skipped and count > 0) try out.appendSlice(arena, "  ...\n");
        skipped = false;
        try out.appendSlice(arena, switch (l.kind) {
            .same => "  ",
            .removed => "- ",
            .added => "+ ",
        });
        try out.appendSlice(arena, l.text);
        try out.append(arena, '\n');
        count += 1;
    }
    return out.items;
}

fn split(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, std.mem.cutSuffix(u8, text, "\n") orelse text, '\n');
    while (parts.next()) |part| try list.append(arena, part);
    return list.items;
}

fn compare(arena: std.mem.Allocator, a: []const []const u8, b: []const []const u8) ![]const Line {
    var out: std.ArrayList(Line) = .empty;
    var start: usize = 0;
    while (start < a.len and start < b.len and std.mem.eql(u8, a[start], b[start])) start += 1;
    var end: usize = 0;
    while (end < a.len - start and end < b.len - start and std.mem.eql(u8, a[a.len - 1 - end], b[b.len - 1 - end])) end += 1;
    for (a[0..start]) |text| try out.append(arena, .{ .kind = .same, .text = text });

    const x = a[start .. a.len - end];
    const y = b[start .. b.len - end];
    var i: usize = 0;
    var j: usize = 0;
    if (x.len * y.len <= max_cells) {
        // common[i * width + j] is the length of the longest common part of x[i..] and y[j..].
        const width = y.len + 1;
        const common = try arena.alloc(u32, (x.len + 1) * width);
        @memset(common, 0);
        var row = x.len;
        while (row > 0) {
            row -= 1;
            var column = y.len;
            while (column > 0) {
                column -= 1;
                common[row * width + column] = if (std.mem.eql(u8, x[row], y[column]))
                    common[(row + 1) * width + column + 1] + 1
                else
                    @max(common[(row + 1) * width + column], common[row * width + column + 1]);
            }
        }
        while (i < x.len and j < y.len) {
            if (std.mem.eql(u8, x[i], y[j])) {
                try out.append(arena, .{ .kind = .same, .text = x[i] });
                i += 1;
                j += 1;
            } else if (common[(i + 1) * width + j] >= common[i * width + j + 1]) {
                try out.append(arena, .{ .kind = .removed, .text = x[i] });
                i += 1;
            } else {
                try out.append(arena, .{ .kind = .added, .text = y[j] });
                j += 1;
            }
        }
    }
    for (x[i..]) |text| try out.append(arena, .{ .kind = .removed, .text = text });
    for (y[j..]) |text| try out.append(arena, .{ .kind = .added, .text = text });
    for (a[a.len - end ..]) |text| try out.append(arena, .{ .kind = .same, .text = text });
    return out.items;
}

test lines {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const cases = [_][3][]const u8{
        .{ "a\nb\n", "a\nb\n", "" },
        .{ "a\nb\nc\n", "a\nx\nc\n", "  a\n- b\n+ x\n  c\n" },
        .{ "a\n", "a\nb\n", "  a\n+ b\n" },
        .{ "1\n2\n3\n4\n5\nx\n5\n4\n3\n2\n1\n", "1\n2\n3\n4\n5\ny\n5\n4\n3\n2\n1\n", "  3\n  4\n  5\n- x\n+ y\n  5\n  4\n  3\n" },
        .{ "x\n1\n2\n3\n4\n5\n6\n7\ny\n", "1\n2\n3\n4\n5\n6\n7\n", "- x\n  1\n  2\n  3\n  ...\n  5\n  6\n  7\n- y\n" },
    };
    for (cases) |case| try std.testing.expectEqualStrings(case[2], try lines(state.allocator(), case[0], case[1]));
}
