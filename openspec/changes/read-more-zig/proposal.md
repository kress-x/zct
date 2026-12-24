# Proposal

## Why

On the six test projects, zct meets 4,122 places that it cannot read. Each hides what comes after it on the path, and turns the ownership checks off for the whole function. Rust reads all of its own language, so its answer always covers the whole function.

## What Changes

- zct works out `comptime` conditions about the target and takes that branch only. An unknown one, such as a build option, has the same value throughout a function.
- Floats: literals, arithmetic, comparisons and conversions become values that nothing is known of.
- `@bitCast` and `@fromBackingInt` give any value of their type, if no pointer is involved.
- `xs.ptr`, captures by pointer and of the tag in a `switch`, and assignments to a part of a value are read.
- `//@ ignore cast "why"` before a statement takes its pointer casts on trust. zct then forgets what it knew of memory, and counts the comment.
- New option `--target`, with the machine zct runs on as the default.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `zig-subset`: the constructs above.
- `annotations`: `ignore cast`.
- `cli`: `--target`.
- `diagnostics`: casts taken on trust are named and counted.

## Impact

- `src/translate.zig`, `src/flow.zig`, `src/annotations.zig`, `src/digest.zig` and `src/cli.zig`.
- More code read means more errors of the other kinds, and more time; the design sets the limits.
- Fourth of six changes. It comes after `quiet-ownership`, since ownership errors past an unread place were mostly false when `report-around-gaps` tried it.
- The names Claude picked are provisional; the design lists them under Provisional names.
