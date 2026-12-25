# zbook

A workshop for building components on their own, like Storybook, with a server written in Zig that
renders every story to HTML. Requires Zig 0.16 on Linux or macOS.

**Status:** early. You can browse and preview stories written in Zig, and the browser follows as you save.
There are no docs or tests yet. JavaScript frameworks are planned.
It has been tried on Linux only so far.

## Try it

```sh
git clone https://github.com/dbrrt/zbook.git && cd zbook
zig build -Doptimize=ReleaseSafe
export PATH="$PWD/zig-out/bin:$PATH"

zbook init ~/my-components && cd ~/my-components
zbook dev      # http://localhost:6006
```

In a project that already has a `build.zig`, `zbook init` changes nothing and prints what to add.

## Write a story

A component is a function that writes HTML:

```zig
// src/badge.zig
const zbook = @import("zbook");

pub const Args = struct { label: []const u8, count: u32 = 0 };

pub fn badge(h: *zbook.Html, args: Args) !void {
    try h.open("span", .{ .class = "badge", .@"data-count" = args.count });
    try h.text(args.label);
    try h.close("span");
}
```

A story is that component with particular arguments. Put stories in a file that ends in `.stories.zig`:

```zig
// src/badge.stories.zig
const zbook = @import("zbook");
const badge = @import("badge.zig");

pub const meta: zbook.Meta = .{ .title = "Status/Badge" };
pub const render = badge.badge;
const Story = zbook.Story(badge.Args);

pub const empty: Story = .{ .args = .{ .label = "Inbox" } };
pub const manyUnread: Story = .{ .args = .{ .label = "Inbox", .count = 120 } };
```

These appear as "Empty" and "Many unread" under Status, Badge. Each has a permanent link, such as
`/story/status-badge--many-unread`. Two stories with the same link are a compile error.

### Controls

zbook shows a control for each field of `Args`: booleans, integers, floats, enums, text, optionals of
these, and structs of these. The address keeps what you change, so a copied link shows the same thing:
`/story/status-badge--empty?arg.count=3`. A value that does not fit is reported and not used.

### Safety

Text and attributes are escaped. `javascript:` links are blocked, and attributes that hold code, such as
`onclick`, accept only `zbook.raw(...)`.

## How it works

Your stories compile into their own program. `zbook dev` starts it and asks it for HTML, so a story that
crashes or hangs shows an error in its preview while the others keep working. When a file in the project
changes, zbook rebuilds and switches over once the new stories answer; until then the last good build stays
up, with the compiler's message over it. Files outside the project directory, such as a local dependency, are not watched. The
[protocol](docs/protocol.md) is open to other languages. The server listens on localhost only.

## Develop

```sh
zig build test
```
