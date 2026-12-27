<h1 align="center">zbook</h1>

<p align="center">
<b>A workshop for building components on their own.</b>
</p>

<p align="center">
  <a href="https://ziglang.org/download/"><img alt="Zig 0.16.0" src="https://img.shields.io/badge/zig-0.16.0-f7a41d.svg" /></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#usage">Usage</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#security">Security</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/landing-dark.png">
  <img src="docs/images/landing-light.png" alt="The landing page: the workshop name, Get started and Browse components, and live previews of the example components.">
</picture>

```zig
// src/button.zig
const zbook = @import("zbook");

pub const Kind = enum { primary, secondary };

pub const Args = struct {
    label: []const u8 = "Save changes",
    kind: Kind = .primary,
    disabled: bool = false,
};

pub fn button(h: *zbook.Html, args: Args) !void {
    try h.element("button", .{
        .type = "button",
        .style = switch (args.kind) {
            .primary => "padding: 10px 18px; border: 0; border-radius: 8px; background: #0b57d0; color: #fff",
            .secondary => "padding: 10px 18px; border: 1px solid #747775; border-radius: 8px; background: #fff; color: #0b57d0",
        },
        .disabled = args.disabled,
    }, args.label);
}
```

```zig
// src/button.stories.zig
const zbook = @import("zbook");
const button = @import("button.zig");

pub const meta: zbook.Meta = .{ .title = "Forms/Button" };
pub const render = button.button;
const Story = zbook.Story(button.Args);

pub const primary: Story = .{ .args = .{} };
pub const secondary: Story = .{ .args = .{ .kind = .secondary, .label = "Cancel" } };
pub const disabled: Story = .{ .args = .{ .disabled = true } };
```

## Install

zbook needs Zig 0.16.0 on Linux or macOS.

```sh
git clone https://github.com/dbrrt/zbook.git && cd zbook
zig build -Doptimize=ReleaseSafe
export PATH="$PWD/zig-out/bin:$PATH"
```

## Features

- Open on a landing page, then browse every component as a live card.
- Preview a story, change its arguments, and keep those changes in the address.
- Read a Docs page for each component: the first story, the arguments, then the other stories.
- Reload the browser as you save. A story that fails to build stays in its own preview.
- Write stories in Zig, or in JavaScript and TypeScript with React, Vue, Svelte, or HTML.
- Test stored HTML, steps in Chrome, accessibility rules, and screenshots.
- Write the workshop as a static site with `zbook build`.

## Quick start

Create a project, then open the workshop at http://localhost:6006.

```sh
zbook init ~/my-components && cd ~/my-components
zbook dev
```

In a directory that already has a `build.zig`, `zbook init` leaves the files as they are and prints what to add.

To try the examples in this repository:

```sh
just dev
```

## Usage

`index.md` is the landing page. Its heading is the brand, and the first paragraph is the line under it. `/components` lists every component by group.

![The catalog: every component in a live preview, grouped as Data, Forms, Layout, and Navigation.](docs/images/catalog.png)

A story is a component with particular arguments. Files that end in `.stories.zig` become stories. `primary` and `secondary` appear as "Primary" and "Secondary" under Forms, Button. Each has a permanent link, such as `/story/forms-button--primary`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workshop-dark.png">
  <img src="docs/images/workshop-light.png" alt="A story in the workshop: the tree of stories on the left, a sign-in form as the preview, and controls for its arguments below it.">
</picture>

### Controls

zbook shows a control for each field of `Args`: booleans, integers, floats, enums, text, lists, tagged unions, optionals, and structs of these. A copied link shows the same values, as `/story/forms-button--primary?arg.label=Buy`. A value that does not fit is reported and left unused.

Where the type does not say how to edit an argument, a hint on `zbook.Meta` does:

```zig
pub const meta: zbook.Meta = .{ .title = "Forms/Button", .hints = &.{
    .{ .arg = "background", .control = .color, .group = "Look" },
    .{ .arg = "count", .control = .{ .range = .{ .min = 0, .max = 200 } } },
    .{ .arg = "test_id", .control = .hidden },
} };
```

There is also `.date`. A story file in JavaScript says the same with `argTypes`.

### The preview

The toolbar sets size, background, zoom, outlines, measure, state, motion, and text. Your choice stays as you move between stories. A file or a story can start with its own:

```zig
pub const meta: zbook.Meta = .{ .title = "Navigation/Menu", .canvas = .{ .size = .{ .width = 390, .height = 844 } } };
```

Compare, next to the preview, shows a story many times on one page: for every value of an argument, for every theme, at several widths, or for each combination of these.

Search finds stories by any part of their title and name. `tag:stable` lists the stories with that tag. Press `?` for the keyboard shortcuts.

Below the preview are the story's arguments, a log of its events, its source, and its HTML. Passwords are never logged.

### Decorators, assets, and brand

Put the globals and decorators for the whole project in one file, and name it in `build.zig` with `.project = "workshop.zig"`:

```zig
pub const globals: []const zbook.Global = &.{.{ .name = "theme", .options = &.{ "light", "dark" } }};
pub const assets = "public";
pub const brand: zbook.Brand = .{ .name = "Acme", .logo = "logo.svg" };

pub fn head(h: *zbook.Html) !void {
    try h.open("link", .{ .rel = "stylesheet", .href = "/assets/app.css" });
}
```

Files in `assets` are served under `/assets/`. Hidden files, and links that lead out of the directory, stay unserved.

### Docs and pages

Each component has a Docs page. The texts are the doc comments: on `meta`, on each story, and on the fields of `Args`. The first story is shown large, then the arguments, then the other stories.

![The Docs page of a button: its description, the first story, a table of its arguments, and the next story.](docs/images/docs.png)

A Markdown file in the stories' directory becomes a page. It can show a story on a line of its own, or link to one.

```md
# Buttons

{{story forms-button--primary?arg.label=Buy}}

See [the disabled one](story:forms-button--disabled) or [everything](docs:forms-button).
```

A page that names a story that does not exist fails the build.

### Test

`zbook test` compares the HTML of every story with a stored copy in `snapshots`. `zbook test --update` stores the first copies, and later what you meant to change. Commit the copies.

A story can have steps. `zbook test` does them in Chrome or Chromium, and the Steps panel does them in front of you:

```zig
pub const empty: zbook.Story(Args) = .{ .args = .{}, .steps = &.{
    .{ .fill = .{ .in = .{ .label = "Email" }, .text = "ada@example.com" } },
    .{ .expect = .{ .element = .{ .label = "Email" }, .is = .{ .value = "ada@example.com" } } },
    .{ .click = .{ .role = .{ .type = "button", .name = "Sign in" } } },
} };
```

![The Steps panel below a sign-in form, with each step marked as passed.](docs/images/steps.png)

Elements are found by `role`, `label`, `text`, or `css`. There are also the steps `fill` and `press`. zbook looks for Chrome in the usual places, or uses the one that `CHROME` names. `--no-browser` leaves out all that needs it.

`zbook test` and the Accessibility panel look for missing names, broken roles, unreachable controls, and text too close to the color behind it. A story that breaks a rule on purpose says so with `.ignored_rules = &.{"contrast"}`.

`zbook test --screenshots` compares a picture of each story. Fonts and browsers draw differently from one machine to the next, so make and compare pictures on the same one.

The exit code is 1 when a story fails and 2 when nothing could be tested. `--junit` and `--json` write the results to a file.

### JavaScript

Put a `zbook.json` next to `package.json`. `zbook dev`, `zbook test`, and `zbook build` then read Component Story Format 3 files, such as `button.stories.tsx`:

```json
{ "stories": "src", "framework": "react", "project": ".storybook/preview.tsx" }
```

| Setting | Meaning |
|---|---|
| `stories` | The directory of the stories, or a list of them. `src` if left out |
| `framework` | `react`, `vue`, `svelte`, or `html`. If left out, the one in `package.json` |
| `project` | A file with decorators, parameters, and globals for all stories |
| `server` | `false` if the stories can only be drawn in a browser |
| `runtime` | `node` or `bun`. If left out, Bun where there is a `bun.lock` |
| `public` | A directory whose files are served from the root |

The server renders the HTML, and the browser then hydrates it. Node needs `esbuild`. In `zbook dev`, Bun hotloads the TSX for the browser. For a Storybook project, `zbook migrate` writes `zbook.json` from `.storybook` and lists what does not carry over.

### A website of your stories

`zbook build` writes the stories, docs, and pages to `zbook-site`, or to the directory after `--out`. Controls and search work there too when the stories compile for `wasm32-freestanding`. Without that, build with `--no-wasm`.

## Build from source

Clone the repository, then run the recorded tasks.

| Task | Description |
|---|---|
| `just build` | Build zbook into `zig-out/bin` |
| `just dev` | Build zbook and open the examples at http://localhost:6006 |
| `just test` | Run the tests that need no browser |
| `just test-all` | Run every test, with Node and Chrome where they are installed |
| `zig build test` | Same as `just test` |
| `zig build test-examples test-browser` | Example and browser tests; these need Chrome |
| `zig build test-js` | JavaScript tests; also needs `npm ci` in `tests/js` |

Your stories compile into their own program. `zbook dev` starts it and asks it for HTML. When a file in the project changes, zbook rebuilds and switches over once the new stories answer. The [protocol](docs/protocol.md) is open to other languages. The server listens on localhost only.

## Security

Text and attributes are escaped. `javascript:` links are blocked, and attributes that hold code, such as `onclick`, accept only `zbook.raw(...)`.
