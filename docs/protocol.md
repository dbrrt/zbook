# Render protocol, version 4

zbook does not run stories itself. It starts a **renderer**, a program that knows some stories, and
talks to it over the renderer's standard input and output. `zbook.serve` is the renderer for Zig
stories. A program in any language can be one.

## Frames

Every message is a frame: a 32-bit little-endian length, then that many bytes of UTF-8 JSON. The length
is between 1 and 16 MiB. zbook sends a request and waits for its one answer before it sends the next.
Standard output carries nothing but answers; logs belong on standard error.

Each message is an object with one field, which names the message.

| Request | Answer |
|---------|--------|
| `{"hello":{"version":4}}` | `{"hello":{"version":4}}` |
| `{"list":{}}` | `{"index":{"stories":[{"id":"forms-button--primary","title":"Forms/Button","name":"Primary","args":[]}]}}` |
| `{"render":{"id":"forms-button--primary","args":[]}}` | `{"rendered":{"html":"<button>Save</button>","refused":[]}}` |

`hello` is always first. `html` is the content of the page's body and must already be escaped. An `id`
contains only lowercase letters, digits, and hyphens, and is unique. Empty lists can be left out.

## Arguments

`args` in the index describes what a person can change about a story:

```json
{"name":"size","type":"choice","optional":false,"value":"small","options":["small","large"]}
```

`type` is `boolean`, `integer`, `number`, `text`, `choice`, `json`, or `unsupported`. `choice` has `options`.
A `json` argument is a list or an object, written as JSON. It can have an `item`, what a new item of the list starts
as, a `start` for when it has no value, and `options`, with a value of each kind if it can be one of several.
`unsupported` has a `note` instead, which names the real type. Values are always text, such as `"true"` or
`"12"`; an `optional` argument without a value has `null`. An argument can have a `group`, and a
`control`: `color` or `date` for text, or `range` for a number, with `min`, `max`, and `step`. A field of a nested object is one argument with a
dotted name, such as `author.name`.

`args` in a render request holds only what to change, as `{"name":"size","value":"large"}`. A renderer uses
the story's own value for anything it cannot use, and says so in `refused`, as
`{"name":"size","reason":"expected one of: small, large"}`.

## Tags

A story can have `tags`, a list of single words, for finding it.

## Canvas

A story can have `canvas`, which sets how zbook first shows it:
`[{"name":"size","value":"390x844"},{"name":"background","value":"dark"}]`. Backgrounds are `light`, `dark`,
and `checkered`.

## Globals

The index can also have `globals`, choices that apply to every story:
`[{"name":"theme","options":["light","dark"]}]`. The first option is the default. A render request then has
`"globals":[{"name":"theme","value":"dark"}]` with those that differ from it. Ones the renderer cannot use
go into `refused` too.

Any request can be answered with a failure, after which the renderer keeps running:

```json
{"failure":{"code":"render_failed","message":"the story returned error.Broken"}}
```

| Code | Meaning |
|------|---------|
| `version_mismatch` | The renderer does not speak the version in `hello` |
| `bad_request` | The request came before `hello` |
| `unknown_story` | There is no story with this id |
| `render_failed` | The story reported an error; the message is shown to the user |

## Descriptions, source, and actions

A story can have `about`, a text about its component, `description`, a text about itself, and `source`, as
`{"path":"src/button.stories.zig","line":7,"code":"pub const primary ..."}`. Each argument can have a
`description` too. `actions` lists the browser events that zbook logs; without it, those are `click`,
`input`, and `submit`.

The renderer for Zig stories gives `origin` for each story and `sources` for the index instead, and zbook
reads the texts out of the sources. Other renderers should not use these two.

An argument can also have `written`, its type and default as its source has them:
`{"type":"?u8","default":"null"}`.

The index can have `pages`, Markdown files as `{"path":"src/index.md","text":"# Welcome"}`.

## Steps

A story can have `steps`, a list of what to do with it in a browser and what should happen then:

```json
[{"fill":{"in":{"label":"Email"},"text":"ada@example.com"}},
 {"click":{"role":{"type":"button","name":"Send"}}},
 {"press":"Escape"},
 {"expect":{"element":{"css":".menu"},"is":{"hidden":{}}}}]
```

An element is given by `role`, `label`, `text`, or `css`. It can be expected to be `visible`, `hidden`, `focused`,
`disabled`, `enabled`, `checked`, or `unchecked`, each with `{}`, or to have the given `text`, `contains`, or
`value`, or `attribute`, as `{"name":"open","value":""}`.

## Tests

`screenshot` is how a picture of the story is compared, `{"mask":[".clock"],"tolerance_percent":0.1,"skip":false}`,
and `ignored_rules` lists the rules of accessibility that it breaks on purpose, such as `["contrast"]`.

## Head, assets, and brand

The index can have `head`, markup for the head of every preview, and `assets`, a directory relative to where
the renderer runs. zbook serves the files in it under `/assets/`.
`public` is a directory whose files zbook serves from the root, where it has no page of its own.
`bundles` is a directory of scripts and styles that the renderer made. zbook serves it under `/_client/`, also on a
static site. In `zbook dev` with Bun, that directory can start empty: Bun writes each client bundle when the browser
asks for it. `rendered` can have a `head` too, with markup that this story alone needs, such as its script.
If the page has an element with the id `zbook-story`, `zbook test` waits up to 5 seconds until a script sets
`data-zbook` on the `html` element.
`brand` is `{"name":"Acme","logo":"logo.svg"}`, where the logo is one of the assets.

## Stopping

A renderer exits when its standard input closes. zbook allows 30 seconds for the answer to `hello`, so load the stories before giving it. It stops one that takes longer than 5 seconds to
answer or sends anything it does not understand, and starts a new one for the next request.
