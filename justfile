# List the recipes
default:
    @just --list

# Build zbook into zig-out/bin
build *args:
    zig build {{ args }}

# Build zbook and open the examples in the workshop, as `just dev --port 7000`
dev *args: build
    cd examples && ../zig-out/bin/zbook dev {{ args }}

# Run the tests that need no browser
test:
    zig build test

# Run every test, with Node and Chrome where they are installed
test-all:
    zig build test test-examples test-js test-browser
