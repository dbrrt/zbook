# zbook

A workshop for building components on their own, like Storybook, with a server written in Zig that
renders every story to HTML. Requires Zig 0.16 on Linux or macOS.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workshop-dark.png">
  <img src="docs/images/workshop-light.png" alt="The workshop: a tree of stories on the left, a sign-in form as the preview, and controls for its arguments below it.">
</picture>

**Status:** early. You can browse, preview, and test stories written in Zig, or in JavaScript and TypeScript with
React, Vue, Svelte, or plain HTML. The browser follows as you save.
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

zbook shows a control for each field of `Args`: booleans, integers, floats, enums, text, lists, tagged unions,
optionals, and structs of these. The address keeps what you change, so a copied link shows the same thing:
`/story/status-badge--empty?arg.count=3`. A value that does not fit is reported and not used.

Where the type does not say how to edit an argument, a hint on `zbook.Meta` does. One that does not fit is a compile
error:

```zig
pub const meta: zbook.Meta = .{ .title = "Status/Badge", .hints = &.{
    .{ .arg = "background", .control = .color, .group = "Look" },
    .{ .arg = "count", .control = .{ .range = .{ .min = 0, .max = 200 } } },
    .{ .arg = "test_id", .control = .hidden },
} };
```

There is also `.date`. A story file in JavaScript says the same with `argTypes`.

### Decorators and globals

A decorator writes something around a story. A global is a choice in the toolbar that stays as you move
between stories. Put the ones for the whole project in one file, and name it in `build.zig` with
`.project = "workshop.zig"`, relative to `.dir`:

```zig
// src/workshop.zig
const zbook = @import("zbook");

pub const globals: []const zbook.Global = &.{.{ .name = "theme", .options = &.{ "light", "dark" } }};
pub const decorators: []const zbook.Decorator = &.{themed};

fn themed(h: *zbook.Html, scene: zbook.Scene) !void {
    try h.open("div", .{ .@"data-theme" = try scene.global("theme") });
    try scene.story(h);
    try h.close("div");
}
```

`zbook.Meta` and each story take `.decorators` as well. The project's are outermost, then the file's, then
the story's; in a list, the first is outermost.

### Styles, fonts, and images

The project file can also name a directory of files, served under `/assets/`, and write into the head of
every preview:

```zig
pub const assets = "public"; // relative to build.zig

pub fn head(h: *zbook.Html) !void {
    try h.open("link", .{ .rel = "stylesheet", .href = "/assets/app.css" }); // public/app.css
}
```

Hidden files, and links that lead out of the directory, are not served.

### Size and background

The toolbar sets the preview's size, background, and zoom, and can outline or measure elements. Your choice
stays as you move between stories. A file or a story can start with its own:

```zig
pub const meta: zbook.Meta = .{ .title = "Navigation/Tab bar", .canvas = .{ .size = .{ .width = 390, .height = 844 } } };
pub const night: Story = .{ .args = .{}, .canvas = .{ .background = .dark } };
```

The `text` choice gives every text argument something harder: long, with accents as in a translation, empty, or on a
page that runs from right to left.

`state` shows a story as if every element in it were hovered, focused, pressed, or disabled. `motion` slows animations
down, holds them at a point such as 50%, or gives what a person sees who asked for less motion. Both work on the style
sheets that the page can read, so styles from another website stay as they are.

### Compare

Compare, next to the preview, shows a story many times on one page: for every value of an argument, for every theme,
at several widths, or for each combination of these. Each frame is a page of its own, so media queries see its width.
The frames scroll together. A page shows 48 at most, and says how many there are.

### Search and keyboard

Search finds stories by any part of their title and name, and by the first letters of the words, as `fbp` for
Forms/Button/Primary. `tag:stable` lists the stories with that tag, which `zbook.Meta` and each story can set
with `.tags = &.{"stable"}`. Press `?` for the keyboard shortcuts.

### Panels

Below the preview are the story's arguments, a log of its events, its source, and its HTML. The log shows
clicks, input, and submitted forms; choose other events with `.actions = &.{"keydown"}` on `zbook.Meta` or a
story. Passwords are never logged. The doc comment on an argument shows when you point at its name.

The sidebar shows `pub const brand: zbook.Brand = .{ .name = "Acme", .logo = "logo.svg" };` from the project
file, where the logo is one of the assets.

### Documentation

Each component has a Docs page with its description, its arguments with their types and defaults, and all of
its stories. The texts are the doc comments: on `meta`, on each story, and on the fields of `Args`.

![The Docs page of a button: its description, a table of its arguments, and its first story.](docs/images/docs.png)

A Markdown file in the stories' directory becomes a page. It can show a story on a line of its own, or link to
one. `index.md` is what zbook opens first. `/components` lists every component, each in a preview of its first
story.

```md
# Buttons

{{story forms-button--primary?arg.label=Buy}}

See [the disabled one](story:forms-button--disabled) or [everything](docs:forms-button).
```

A page that names a story that does not exist fails the build.

### A website of your stories

`zbook build` writes the stories, docs, and pages to `zbook-site`, or to the directory after `--out`. Any host for
static files can serve it, at any address. The same input gives the same files.

Controls and search work there too: the stories are also compiled to WebAssembly, which a service worker calls.
This needs HTTPS or localhost, and stories that compile for `wasm32-freestanding`. Without those, build with
`--no-wasm`, which leaves controls and search out.

zbook replaces the whole output directory, but only one that it wrote or that is empty.

### Test

`zbook test` compares the HTML of every story with a stored copy in `snapshots`, and shows the lines that differ.
`zbook test --update` stores the first copies, and later what you meant to change. Commit the copies. To test some
stories only, give a part of their ids: `zbook test forms-button`.

A story can have steps. `zbook test` does them in Chrome or Chromium, without a window, and the Steps panel does
them in front of you:

```zig
const button: zbook.Element = .{ .role = .{ .type = "button", .name = "Account" } };

pub const opens: zbook.Story(Args) = .{ .args = .{}, .steps = &.{
    .{ .click = button },
    .{ .expect = .{ .element = .{ .css = "#menu" }, .is = .visible } },
} };
```

![The Steps panel below a sign-in form, with each step and whether it worked.](docs/images/steps.png)

Elements are found by `role`, `label`, `text`, or `css`, and exactly one visible element has to match. There are also
the steps `fill` and `press`. Each step is tried for two seconds. A page whose script throws an error fails as well.
The events come from a script, so the browser does not add its own reaction to a key: `press` "Tab" does not move the
focus.

zbook looks for Chrome in the usual places, or uses the one that `CHROME` names. `--no-browser` leaves out all that
needs it.

#### Accessibility

`zbook test` and the Accessibility panel look for mistakes that a program can find, before and after the steps:

| Rule | Finds |
|------|-------|
| `name`, `alt` | controls without a name, images without a description |
| `role`, `aria` | roles and attributes that do not exist, ids that lead nowhere, states that are missing |
| `focus`, `hidden` | controls that the keyboard cannot reach, or reaches although they are hidden |
| `nested`, `list`, `heading`, `id` | controls in controls, items without a list, skipped heading levels, ids used twice |
| `contrast` | text too close to the color behind it. Text on an image is left out |

A story that breaks a rule on purpose says so: `.ignored_rules = &.{"contrast"}`, or the same in `meta`. Passing does
not make a component accessible. Try it with a keyboard and a screen reader, too.

#### Screenshots

`zbook test --screenshots` also compares a picture of each story, taken after its steps, and writes a page that shows
what changed. `--update` works as before. A story can cover what differs each time, allow a share of the pixels to
differ, or be left out:

```zig
.screenshot = .{ .mask = &.{".clock"}, .tolerance_percent = 0.1 },
```

Fonts and browsers draw differently from one machine to the next, so make and compare pictures on the same one, such as
your CI. Each picture notes the browser that made it, and a failure says when that was another.

#### In CI

The exit code is 1 when a story fails and 2 when nothing could be tested, as when the stories do not build. `--junit`
and `--json` write the results to a file. `--jobs` sets how many stories are tested at a time.

```yaml
# .github/workflows/stories.yml
on: [push]
jobs:
  stories:
    runs-on: ubuntu-latest # has Chrome
    steps:
      - uses: actions/checkout@v4
      - uses: mlugg/setup-zig@v2
        with: { version: 0.16.0 }
      - run: git clone --depth 1 https://github.com/dbrrt/zbook.git ../zbook && cd ../zbook && zig build -Doptimize=ReleaseSafe
      - run: ../zbook/zig-out/bin/zbook test --junit results.xml
      - uses: actions/upload-artifact@v4
        if: always()
        with: { name: results, path: results.xml }
```

### Stories in JavaScript

Put a `zbook.json` next to `package.json`, and `zbook dev`, `zbook test`, and `zbook build` read files in Component
Story Format 3, such as `button.stories.tsx`:

```json
{ "stories": "src", "framework": "react", "project": ".storybook/preview.tsx" }
```

| Setting | Meaning |
|---|---|
| `stories` | The directory of the stories, or a list of them. `src` if left out |
| `framework` | `react`, `vue`, `svelte`, or `html` for functions that return a string. If left out, the one in `package.json` |
| `project` | A file with decorators, parameters, and globals for all stories |
| `server` | `false` if the stories can only be drawn in a browser, for example because they use MSW |
| `runtime` | `node` or `bun`. If left out, Bun where there is a `bun.lock` |
| `public` | A directory whose files are served from the root, such as `public/logo.png` as `/logo.png` |
| `assets`, `head`, `brand` | A directory to serve under `/assets/`, a file with markup for the head, and `{ "name", "logo" }` |

The server renders the complete HTML, and the browser then hydrates it. A difference between the two fails
`zbook test`. A story that only works in a browser sets `parameters: { zbook: { server: false } }`; its stored HTML is
empty, so test it with steps and screenshots. Steps, canvas, and
screenshot settings go into `parameters.zbook` as well.

Node needs `esbuild` in the project, and Bun has its own bundler. In `zbook dev`, Bun hotloads the TSX for the
browser: each preview asks Bun for the client bundle of that story, made from the files as they are now. zbook
compiles Svelte and Vue components with the compiler that the project has installed. It writes to `.zbook`, which
ignores itself in Git.

For a Storybook project, `zbook migrate` writes `zbook.json` from `.storybook`, and lists each place that uses
something zbook does not have. It changes no other file.

Not supported: `play` functions, addons, MDX, and settings of Vite or webpack. Import aliases are read from
`tsconfig.json`, and `import.meta.env` has the variables that start with `VITE_` or `STORYBOOK_`. A website from `zbook build` has no
controls or search for these stories.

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
zig build test-examples test-browser   # these need Chrome
zig build test-js                      # also needs `npm ci` in the directories of tests/js
```
