//! The site and a project's stories in one WebAssembly module, for a static host. src/site/worker.js
//! calls it.
const std = @import("std");
const zbook = @import("zbook");
const site = @import("site.zig");
const protocol = zbook.protocol;

const gpa = std.heap.wasm_allocator;
var kept: std.heap.ArenaAllocator = .init(gpa);
var request: std.heap.ArenaAllocator = .init(gpa);
var index: ?protocol.Index = null;
var message: [4096]u8 = undefined;
var message_len: usize = 0;

/// Remembers the message for the page that says what happened, and stops the module.
pub const panic = std.debug.FullPanic(struct {
    fn stop(text: []const u8, _: ?usize) noreturn {
        message_len = @min(text.len, message.len);
        @memcpy(message[0..message_len], text[0..message_len]);
        @trap();
    }
}.stop);

/// Adds the functions that the worker calls.
pub fn exportFor(comptime book: zbook.Book) void {
    const stories = comptime zbook.renderer.stories(book);
    const functions = struct {
        fn allocate(len: usize) callconv(.c) ?[*]u8 {
            return (request.allocator().alloc(u8, len) catch return null).ptr;
        }

        /// Takes the index that the host has read descriptions and source into.
        fn load(ptr: [*]const u8, len: usize) callconv(.c) bool {
            index = protocol.decode(protocol.Index, kept.allocator(), ptr[0..len]) catch return false;
            _ = request.reset(.retain_capacity);
            return true;
        }

        /// Answers "<path>?<query>" with JSON: the length in the upper half, the address in the lower.
        fn respond(ptr: [*]const u8, len: usize, problem_len: usize) callconv(.c) u64 {
            defer _ = request.reset(.retain_capacity);
            const arena = request.allocator();
            const input = ptr[0..len];
            const address = input[0 .. len - problem_len];
            var problem = input[len - problem_len ..];
            const question = std.mem.indexOfScalar(u8, address, '?') orelse address.len;
            const path = std.mem.trimEnd(u8, address[0..question], "/");
            const reply = site.respond(arena, .{
                .book = index,
                .revision = "",
                .links = site.Links.below(path),
                .renderer = .{ .context = @ptrCast(&problem), .render = render },
            }, if (path.len == 0) "/" else path, std.mem.trimStart(u8, address[question..], "?")) catch return 0;
            const json = std.json.Stringify.valueAlloc(arena, .{
                .status = reply.status,
                .type = reply.content_type,
                .body = reply.body,
                .location = reply.location,
            }, .{}) catch return 0;
            return @as(u64, json.len) << 32 | @intFromPtr(json.ptr);
        }

        fn render(context: *anyopaque, arena: std.mem.Allocator, asked: @FieldType(protocol.Request, "render")) error{OutOfMemory}!site.Rendered {
            // Set when the story has just stopped the module.
            const problem: *const []const u8 = @ptrCast(@alignCast(context));
            if (problem.len > 0) return .{ .problem = .{ .text = "The story crashed.", .detail = problem.* } };
            var greeted = true;
            const answer = zbook.renderer.respond(arena, stories, .{ .render = asked }, &greeted) catch return error.OutOfMemory;
            return switch (answer) {
                .rendered => |rendered| .{ .rendered = rendered },
                .failure => |f| .{ .problem = .{ .text = f.message } },
                else => unreachable,
            };
        }

        fn panicMessage() callconv(.c) u64 {
            return @as(u64, message_len) << 32 | @intFromPtr(&message);
        }
    };
    @export(&functions.allocate, .{ .name = "allocate" });
    @export(&functions.load, .{ .name = "load" });
    @export(&functions.respond, .{ .name = "respond" });
    @export(&functions.panicMessage, .{ .name = "panicMessage" });
}
