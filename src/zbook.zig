//! What a story file imports as `zbook`.
const story = @import("story.zig");
const html = @import("html.zig");

pub const Meta = story.Meta;
pub const Story = story.Story;
pub const Canvas = story.Canvas;
pub const Decorator = story.Decorator;
pub const Scene = story.Scene;
pub const Global = story.Global;
pub const Html = html.Html;
pub const Raw = html.Raw;
pub const raw = html.raw;
pub const serve = @import("serve.zig").serve;

/// For the host. Story files do not need these.
pub const protocol = @import("protocol.zig");
pub const Entry = story.Entry;
pub const index = story.index;

test {
    _ = @import("args.zig");
    _ = html;
    _ = story;
    _ = protocol;
    _ = @import("serve.zig");
}
