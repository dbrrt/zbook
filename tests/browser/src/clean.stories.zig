//! Close to the mistakes in accessibility.stories.zig, and right.
const zbook = @import("zbook");
const bad = @import("accessibility.stories.zig");

pub const meta: zbook.Meta = .{ .title = "Clean" };
pub const render = bad.render;
const Story = zbook.Story(bad.Markup);

fn clean(comptime html: []const u8) Story {
    return .{ .args = .{ .html = html } };
}

pub const names = clean("<button><svg width=9 height=9 aria-hidden=true></svg><span style='position:absolute;width:1px;height:1px;overflow:hidden'>Close</span></button><label>Password <input type=password></label><a href=/x><img src=data: alt=Home></a><input type=submit><select aria-label=Size><option></option><option>S</option></select><div style='display:none'><button></button></div>");
pub const images = clean("<img src=data: alt=''><img src=data: role=presentation>");
pub const roles = clean("<div role='text none'>x</div><button aria-expanded=false aria-controls=later>Menu</button><input type=checkbox aria-label=On><div role=checkbox aria-checked=mixed tabindex=0>All</div><div role=button aria-disabled=true>Later</div>");
pub const structure = clean("<h2>Two</h2><h3>Three</h3><h2>Two</h2><ul><li>One</ul><div role=list><li>Two</li></div><a href=/x>Card</a><button>Buy</button><i id=a>1</i><i id=a>2</i>");
pub const colors = clean("<p style='color:#767676'>Enough</p><p style='color:#949494;font-size:24px'>Large</p><button disabled style='color:#ccc'>Off</button><p style='color:#fff;background:linear-gradient(#000,#111)'>On an image</p><p style='color:#fff;background:#000'><span>White</span></p><p style='opacity:0'>Unseen</p>");
pub const modal = clean("<div aria-hidden=true><button>Open</button></div><span tabindex=0 aria-hidden=true></span><div role=dialog aria-label=Settings><button>Close</button></div>");
pub const hidden = clean("<div aria-hidden=true><button tabindex=-1>Save</button></div>");
