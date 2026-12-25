//! Steps that have to fail, each for its own reason, and some that have to work.
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Steps" };
const Args = struct { script: []const u8 = "" };

pub fn render(h: *zbook.Html, args: Args) !void {
    try h.markup(zbook.raw(
        \\<button type=button>One</button>
        \\<button type=button disabled>Two</button>
        \\<input aria-label=Name>
        \\<select aria-label=Size><option value=s>Small</option><option value=l>Large</option></select>
        \\<div id=cover style="position:fixed;inset:200px 0 0 0;z-index:1;background:#eee"></div>
        \\<button type=button style="position:fixed;top:300px">Under</button>
        \\<div id=root></div>
        \\<script>
    ));
    try h.markup(zbook.raw(args.script));
    try h.markup(zbook.raw("</script>"));
}

const S = zbook.Story(Args);

fn button(comptime name: []const u8) zbook.Element {
    return .{ .role = .{ .type = "button", .name = name } };
}

const field: zbook.Element = .{ .label = "Name" };
const size: zbook.Element = .{ .label = "Size" };

pub const missing: S = .{ .args = .{}, .steps = &.{ .{ .click = button("One") }, .{ .click = button("Three") } } };
pub const disabled: S = .{ .args = .{}, .steps = &.{.{ .click = button("Two") }} };
pub const several: S = .{ .args = .{}, .steps = &.{.{ .click = .{ .css = "button" } }} };
pub const covered: S = .{ .args = .{}, .steps = &.{.{ .click = button("Under") }} };
pub const wrongValue: S = .{ .args = .{}, .steps = &.{
    .{ .fill = .{ .in = field, .text = "\"<Ada>\" & 'x'" } },
    .{ .expect = .{ .element = field, .is = .{ .value = "Eve" } } },
} };
pub const noOption: S = .{ .args = .{}, .steps = &.{.{ .fill = .{ .in = size, .text = "Huge" } }} };
pub const throws: S = .{ .args = .{ .script = "setTimeout(() => { throw new Error('boom') }, 0)" }, .steps = &.{.{ .click = button("One") }} };
/// A dialog is accepted.
pub const dialog: S = .{ .args = .{ .script = "document.querySelector('button').onclick = ({ target }) => { if (confirm('Sure?')) setTimeout(() => (target.textContent = 'Done'), 100) }" }, .steps = &.{
    .{ .click = button("One") },
    .{ .expect = .{ .element = button("Done"), .is = .visible } },
} };
/// In a shadow root, too.
pub const shadow: S = .{ .args = .{ .script = "root.attachShadow({ mode: 'open' }).innerHTML = '<label>Inner <input></label><p>Shown <b>here</b></p>'" }, .steps = &.{
    .{ .fill = .{ .in = .{ .label = "Inner" }, .text = "x" } },
    .{ .expect = .{ .element = .{ .label = "Inner" }, .is = .focused } },
    .{ .expect = .{ .element = .{ .text = "Shown here" }, .is = .{ .contains = "here" } } },
    .{ .fill = .{ .in = size, .text = "Large" } },
    .{ .expect = .{ .element = size, .is = .{ .value = "l" } } },
} };
