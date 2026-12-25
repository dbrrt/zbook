//! Finds stories by what a person types. Every word has to match, either in the title and name or, as
//! "tag:<tag>", exactly as a tag.
const std = @import("std");
const StoryInfo = @import("zbook").protocol.StoryInfo;

/// The best matches first; equally good ones stay in the order given.
pub fn find(arena: std.mem.Allocator, stories: []const StoryInfo, query: []const u8) error{OutOfMemory}![]const StoryInfo {
    const Hit = struct { story: StoryInfo, score: u32 };
    var hits: std.ArrayList(Hit) = .empty;
    for (stories) |s| {
        const text = try std.fmt.allocPrint(arena, "{s}/{s}", .{ s.title, s.name });
        var total: u32 = 0;
        var words = std.mem.tokenizeAny(u8, query, " \t\n");
        while (words.next()) |word| {
            const points = if (std.mem.cutPrefix(u8, word, "tag:")) |tag| @intFromBool(hasTag(s, tag)) else try score(arena, word, text);
            if (points == 0) break;
            total += points;
        } else try hits.append(arena, .{ .story = s, .score = total });
    }
    std.mem.sort(Hit, hits.items, {}, struct {
        fn better(_: void, a: Hit, b: Hit) bool {
            return a.score > b.score;
        }
    }.better);
    const found = try arena.alloc(StoryInfo, hits.items.len);
    for (found, hits.items) |*f, hit| f.* = hit.story;
    return found;
}

fn hasTag(s: StoryInfo, tag: []const u8) bool {
    for (s.tags) |t| if (std.ascii.eqlIgnoreCase(t, tag)) return true;
    return false;
}

/// 3 when a word of `text` starts with `word`, 2 when `word` is anywhere in it, 1 when its letters are
/// there in order and every jump lands on the start of a word, as "fbp" in "Forms/Button/Primary".
fn score(arena: std.mem.Allocator, word: []const u8, text: []const u8) error{OutOfMemory}!u32 {
    var best: u32 = 0;
    var from: usize = 0;
    while (std.ascii.indexOfIgnoreCasePos(text, from, word)) |at| : (from = at + 1) best = @max(best, @as(u32, if (startsWord(text, at)) 3 else 2));
    if (best > 0) return best;

    // before[j]: the letters so far fit into text[0..j], the last one at j - 1.
    var before = try arena.alloc(bool, text.len + 1);
    var after = try arena.alloc(bool, text.len + 1);
    @memset(before, false);
    before[0] = true;
    for (word) |letter| {
        var seen = false;
        after[0] = false;
        for (text, 0..) |c, j| {
            seen = seen or before[j];
            after[j + 1] = std.ascii.toLower(c) == std.ascii.toLower(letter) and (if (startsWord(text, j)) seen else before[j] and j > 0);
        }
        std.mem.swap([]bool, &before, &after);
    }
    return @intFromBool(std.mem.indexOfScalar(bool, before, true) != null);
}

fn startsWord(text: []const u8, at: usize) bool {
    if (at == 0) return true;
    const previous = text[at - 1];
    return !std.ascii.isAlphanumeric(previous) and previous < 0x80 or std.ascii.isUpper(text[at]) and std.ascii.isLower(previous);
}

const testing = std.testing;

test find {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const stories = [_]StoryInfo{
        .{ .id = "1", .title = "Data/Subform", .name = "Primary" },
        .{ .id = "2", .title = "Forms/Button", .name = "Primary", .tags = &.{ "stable", "input" } },
        .{ .id = "3", .title = "Forms/DatePicker", .name = "With \u{fc}ber text" },
        .{ .id = "4", .title = "Forms/Button", .name = "Disabled", .tags = &.{"beta"} },
    };
    const cases = [_][2][]const u8{
        .{ "", "1234" },             .{ "form", "2341" },    .{ "FBP", "2" },    .{ "dp", "13" },
        .{ "button prim", "2" },     .{ "tag:stable", "2" }, .{ "tag:sta", "" }, .{ "tag:Beta button", "4" },
        .{ "tag:beta primary", "" }, .{ "uttno", "" },       .{ "bto", "" },     .{ "\u{fc}ber", "3" },
        .{ "picker", "3" },          .{ "zzz form", "" },
    };
    for (cases) |case| {
        var ids: std.ArrayList(u8) = .empty;
        for (try find(state.allocator(), &stories, case[0])) |s| try ids.appendSlice(state.allocator(), s.id);
        testing.expectEqualStrings(case[1], ids.items) catch |e| {
            std.debug.print("query \"{s}\"\n", .{case[0]});
            return e;
        };
    }
}
