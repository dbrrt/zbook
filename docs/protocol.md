# Render protocol, version 1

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
| `{"hello":{"version":1}}` | `{"hello":{"version":1}}` |
| `{"list":{}}` | `{"stories":[{"id":"forms-button--primary","title":"Forms/Button","name":"Primary"}]}` |
| `{"render":{"id":"forms-button--primary"}}` | `{"html":"<button>Save</button>"}` |

`hello` is always first. `html` is the content of the page's body and must already be escaped. An `id`
contains only lowercase letters, digits, and hyphens, and is unique.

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

## Stopping

A renderer exits when its standard input closes. zbook stops one that takes longer than 5 seconds to
answer or sends anything it does not understand, and starts a new one for the next request.
