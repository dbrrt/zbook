//! Reads the PNG images that browsers write, notes in them where they come from, and compares them.
const std = @import("std");

pub const Image = struct {
    width: u32,
    height: u32,
    /// Four bytes for each pixel: red, green, blue, alpha.
    pixels: []const u8,
};

pub const Error = error{ OutOfMemory, BadImage };

const signature = "\x89PNG\r\n\x1a\n";
/// Larger than any screenshot that zbook takes.
const max_pixels = 64 * 1024 * 1024;

const Chunk = struct { name: *const [4]u8, data: []const u8, end: usize };

fn chunkAt(file: []const u8, at: usize) Error!Chunk {
    if (file.len - at < 12) return error.BadImage;
    const len = std.mem.readInt(u32, file[at..][0..4], .big);
    if (file.len - at - 12 < len) return error.BadImage;
    return .{ .name = file[at + 4 ..][0..4], .data = file[at + 8 ..][0..len], .end = at + 12 + len };
}

/// Images with 8 bits a channel, with or without transparency, that are not interlaced.
pub fn decode(arena: std.mem.Allocator, file: []const u8) Error!Image {
    if (!std.mem.startsWith(u8, file, signature)) return error.BadImage;
    const header = try chunkAt(file, signature.len);
    if (!std.mem.eql(u8, header.name, "IHDR") or header.data.len != 13) return error.BadImage;
    const width = std.mem.readInt(u32, header.data[0..4], .big);
    const height = std.mem.readInt(u32, header.data[4..8], .big);
    if (width == 0 or height == 0 or @as(u64, width) * height > max_pixels) return error.BadImage;
    const channels: usize = switch (header.data[9]) {
        2 => 3,
        6 => 4,
        else => return error.BadImage,
    };
    if (header.data[8] != 8 or header.data[12] != 0) return error.BadImage;

    var packed_data: std.ArrayList(u8) = .empty;
    var at = header.end;
    while (true) {
        const chunk = try chunkAt(file, at);
        if (std.mem.eql(u8, chunk.name, "IEND")) break;
        if (std.mem.eql(u8, chunk.name, "IDAT")) try packed_data.appendSlice(arena, chunk.data);
        at = chunk.end;
    }
    // Deflate cannot make data more than about a thousand times smaller, so the size cannot be true.
    if (@as(u64, width) * height * channels / 1100 > packed_data.items.len) return error.BadImage;
    var in: std.Io.Reader = .fixed(packed_data.items);
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);

    const pixels = try arena.alloc(u8, @as(usize, width) * height * 4);
    const stride = width * channels;
    const row = try arena.alloc(u8, stride);
    const above = try arena.alloc(u8, stride);
    @memset(above, 0);
    for (0..height) |y| {
        const filter = inflate.reader.takeByte() catch return error.BadImage;
        inflate.reader.readSliceAll(row) catch return error.BadImage;
        for (row, 0..) |*byte, i| {
            const left: u8 = if (i >= channels) row[i - channels] else 0;
            const corner: u8 = if (i >= channels) above[i - channels] else 0;
            byte.* +%= switch (filter) {
                0 => 0,
                1 => left,
                2 => above[i],
                3 => @intCast((@as(u16, left) + above[i]) / 2),
                4 => paeth(left, above[i], corner),
                else => return error.BadImage,
            };
        }
        for (0..width) |x| {
            const to = pixels[(y * width + x) * 4 ..][0..4];
            @memcpy(to[0..channels], row[x * channels ..][0..channels]);
            if (channels == 3) to[3] = 255;
        }
        @memcpy(above, row);
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn paeth(left: u8, up: u8, corner: u8) u8 {
    const estimate = @as(i16, left) + up - corner;
    const by_left = @abs(estimate - left);
    const by_up = @abs(estimate - up);
    const by_corner = @abs(estimate - corner);
    if (by_left <= by_up and by_left <= by_corner) return left;
    return if (by_up <= by_corner) up else corner;
}

const keyword = "Software\x00";

/// Adds a note, in the place PNG has for the name of the program that made the image.
pub fn withSource(arena: std.mem.Allocator, file: []const u8, source: []const u8) Error![]const u8 {
    if (!std.mem.startsWith(u8, file, signature)) return error.BadImage;
    const at = (try chunkAt(file, signature.len)).end;
    const body = try std.mem.concat(arena, u8, &.{ "tEXt", keyword, source });
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(body.len - 4), .big);
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Crc32.hash(body), .big);
    return std.mem.concat(arena, u8, &.{ file[0..at], &len, body, &sum, file[at..] });
}

pub fn sourceOf(file: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, file, signature)) return null;
    var at: usize = signature.len;
    while (at < file.len) {
        const chunk = chunkAt(file, at) catch return null;
        if (std.mem.eql(u8, chunk.name, "tEXt")) if (std.mem.cutPrefix(u8, chunk.data, keyword)) |source| return source;
        at = chunk.end;
    }
    return null;
}

pub const Difference = struct {
    pixels: usize = 0,
    /// The smallest rectangle around them.
    left: u32 = std.math.maxInt(u32),
    top: u32 = std.math.maxInt(u32),
    right: u32 = 0,
    bottom: u32 = 0,
};

/// Browsers can round a color one way or the other. No eye sees this.
const rounding = 2;

/// Both have to have the same size.
pub fn compare(a: Image, b: Image) Difference {
    var d: Difference = .{};
    for (0..a.height) |y| for (0..a.width) |x| {
        const at = (y * a.width + x) * 4;
        for (a.pixels[at..][0..4], b.pixels[at..][0..4]) |one, other| {
            if (@max(one, other) - @min(one, other) <= rounding) continue;
            d.pixels += 1;
            d.left = @min(d.left, @as(u32, @intCast(x)));
            d.right = @max(d.right, @as(u32, @intCast(x)) + 1);
            d.top = @min(d.top, @as(u32, @intCast(y)));
            d.bottom = @max(d.bottom, @as(u32, @intCast(y)) + 1);
            break;
        }
    };
    return d;
}

const testing = std.testing;

/// Writes an image without compressing it, each row with the filter after the one before.
fn encode(arena: std.mem.Allocator, image: Image, channels: u8) ![]const u8 {
    var raw: std.ArrayList(u8) = .empty;
    const stride = image.width * channels;
    const rows = try arena.alloc(u8, stride * image.height);
    for (0..image.width * image.height) |i| @memcpy(rows[i * channels ..][0..channels], image.pixels[i * 4 ..][0..channels]);
    for (0..image.height) |y| {
        const filter: u8 = @intCast(y % 5);
        try raw.append(arena, filter);
        for (0..stride) |i| {
            const left: u8 = if (i >= channels) rows[y * stride + i - channels] else 0;
            const up: u8 = if (y > 0) rows[(y - 1) * stride + i] else 0;
            const corner: u8 = if (i >= channels and y > 0) rows[(y - 1) * stride + i - channels] else 0;
            try raw.append(arena, rows[y * stride + i] -% switch (filter) {
                1 => left,
                2 => up,
                3 => @as(u8, @intCast((@as(u16, left) + up) / 2)),
                4 => paeth(left, up, corner),
                else => 0,
            });
        }
    }
    var data: std.ArrayList(u8) = .empty;
    try data.appendSlice(arena, &.{ 0x78, 0x01, 1 });
    const len: u16 = @intCast(raw.items.len);
    try data.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToLittle(u16, len)));
    try data.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToLittle(u16, ~len)));
    try data.appendSlice(arena, raw.items);
    try data.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToBig(u32, std.hash.Adler32.hash(raw.items))));

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, signature);
    var header: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, if (channels == 3) 2 else 6, 0, 0, 0 };
    std.mem.writeInt(u32, header[0..4], image.width, .big);
    std.mem.writeInt(u32, header[4..8], image.height, .big);
    for ([_][2][]const u8{ .{ "IHDR", &header }, .{ "IDAT", data.items }, .{ "IEND", "" } }) |chunk| {
        try out.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToBig(u32, @as(u32, @intCast(chunk[1].len)))));
        const body = try std.mem.concat(arena, u8, &chunk);
        try out.appendSlice(arena, body);
        try out.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToBig(u32, std.hash.Crc32.hash(body))));
    }
    return out.items;
}

test decode {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var random: std.Random.DefaultPrng = .init(1);
    for ([_]u8{ 3, 4 }) |channels| {
        const pixels = try arena.alloc(u8, 7 * 11 * 4);
        random.random().bytes(pixels);
        if (channels == 3) for (0..7 * 11) |i| {
            pixels[i * 4 + 3] = 255;
        };
        const image: Image = .{ .width = 7, .height = 11, .pixels = pixels };
        const file = try encode(arena, image, channels);
        const noted = try withSource(arena, file, "Chrome/1");
        try testing.expectEqual(null, sourceOf(file));
        try testing.expectEqualStrings("Chrome/1", sourceOf(noted).?);
        for ([_][]const u8{ file, noted }) |f| {
            const got = try decode(arena, f);
            try testing.expectEqual(7, got.width);
            try testing.expectEqualSlices(u8, pixels, got.pixels);
        }
        // Whatever is cut off or changed is refused or read, never read past.
        for (0..file.len) |end| try testing.expectError(error.BadImage, decode(arena, file[0..end]));
        for (0..500) |_| {
            const broken = try arena.dupe(u8, file);
            broken[random.random().uintLessThan(usize, broken.len)] = random.random().int(u8);
            _ = decode(arena, broken) catch {};
            _ = sourceOf(broken);
        }
    }
}

test compare {
    var a = [_]u8{100} ** (4 * 4 * 4);
    var b = a;
    b[(1 * 4 + 2) * 4] = 101;
    try testing.expectEqual(0, compare(.{ .width = 4, .height = 4, .pixels = &a }, .{ .width = 4, .height = 4, .pixels = &b }).pixels);
    b[(1 * 4 + 2) * 4] = 0;
    b[(3 * 4 + 1) * 4 + 3] = 0;
    const d = compare(.{ .width = 4, .height = 4, .pixels = &a }, .{ .width = 4, .height = 4, .pixels = &b });
    try testing.expectEqual(Difference{ .pixels = 2, .left = 1, .top = 1, .right = 3, .bottom = 4 }, d);
}
