//! Each story of this file breaks the rule it is named after, and no other.
const zbook = @import("zbook");

pub const meta: zbook.Meta = .{ .title = "Bad" };
pub const Markup = struct { html: []const u8 };
const Args = Markup;

pub fn render(h: *zbook.Html, args: Args) !void {
    try h.markup(zbook.raw(args.html));
}

fn bad(comptime html: []const u8) zbook.Story(Args) {
    return .{ .args = .{ .html = html } };
}

pub const name = bad("<button><svg width=9 height=9></svg></button><input type=password><a href=/x><img src=data: alt=''></a>");
pub const alt = bad("<img src='data:image/gif;base64,R0lGODlhAQABAAAAACw=' width=9 height=9>");
pub const role = bad("<div role=buton>Save</div>");
pub const aria = bad("<p aria-labeledby=x>One</p><p aria-describedby=gone>Two</p><div role=checkbox tabindex=0>Three</div>");
pub const focus = bad("<div role=button>Save</div><button tabindex=3>First</button>");
pub const nested = bad("<a href=/x>Card <button>Buy</button></a>");
pub const heading = bad("<h1>One</h1><h3>Three</h3><h2></h2>");
pub const list = bad("<div><li>One</li></div>");
pub const id = bad("<label for=a>First</label><input id=a><input id=a aria-label=Second>");
pub const contrast = bad("<p style='color:#999'>Gray</p><p style='color:oklch(0.8 0.1 200)'>Pale</p><div style='background:#000'><b style='color:rgb(255 255 255 / 40%)'>Faint</b></div>");
pub const hidden = bad("<div aria-hidden=true><button>Save</button></div>");
/// The rule is broken on purpose.
pub const ignored: zbook.Story(Args) = .{ .args = .{ .html = "<p style='color:#999'>Gray</p>" }, .ignored_rules = &.{"contrast"} };
