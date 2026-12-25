# zbook Constitution

zbook is a component workshop, an alternative to Storybook. A server written in Zig renders each story
to HTML; the browser displays that HTML and makes it interactive.

## Core Principles

### I. Zig Renders on the Server

The server, story index, manager interface, and command line MUST be written in Zig. A Zig story MUST
render to complete HTML before any browser script runs. Browser JavaScript MUST be first-party, small,
and limited to what HTML and CSS cannot do.

Components written for a JavaScript framework need a JavaScript runtime. They MUST be rendered by a
separate adapter process that speaks the same protocol as Zig stories. zbook MUST build, run, and pass
its core tests without a JavaScript runtime installed.

### II. Few, Public Dependencies

zbook MUST depend only on the Zig standard library and public packages owned by `dbrrt`, pinned by
commit and content hash. Browsers and JavaScript runtimes MAY be used as external programs by the
features that need them.

zaurus, the `dbrrt` JavaScript runtime, is not public yet. zbook MAY reference it and support it as an
optional runtime, but MUST build, test, and run without access to it until it is public.

### III. A Broken Story Stays Contained

A story that fails to compile, crashes, or hangs MUST NOT take down the server or hide other stories.
The user MUST see which story failed and why.

### IV. Safe by Default

Text and attribute values MUST be escaped unless the author explicitly marks them as raw. The
development server MUST listen on loopback only unless told otherwise. Requests MUST NOT read files
outside the configured directories.

### V. Tested Without a Browser

`zig build test` MUST pass with no browser, JavaScript runtime, or network. Tests that need one MUST be
a separate build step, and MUST report themselves as skipped, never as passed, when it is missing.

### VI. Simplicity

Build only what the current wave needs. Options and extension points MUST have a concrete use.

## Technical Constraints

- The minimum compiler is Zig 0.16.0, recorded in `build.zig.zon`.
- Linux and macOS are supported. Other systems are not claimed until they are tested.
- Performance claims, including comparisons with Storybook, MUST come from a reproducible benchmark in
  the repository that names versions and hardware.

## Development Workflow

- Work follows Spec Kit: specify, plan, tasks, implement. Files in `spec/` and `specs/` are local and
  not committed, so lasting decisions MUST also be recorded in committed documentation.
- A wave is complete only when `zig fmt --check` and the full test suite pass.

## Governance

This constitution takes precedence over other project practices. Amendments state their reason and bump
the version: MAJOR for removing or redefining a principle, MINOR for adding one, PATCH for wording.

**Version**: 1.0.0 | **Ratified**: 2026-12-25 | **Last Amended**: 2026-12-25
