# Proposal

## Why

A first run of zct on a real project gives thousands of errors, 58% of them about claims that Rust leaves to a panic. And a run without errors still promises less than Rust: the summary line counts what zct assumed, and the exit status is 0. A user needs a level with Rust's promise and Rust's quiet, and a way to know that it holds.

## What Changes

- `zct check --only memory` reports what Rust would: ownership, undefined memory, threads, and code zct cannot read. It leaves out claims about indexes, overflow and the like, which Zig itself checks at run time in Debug and ReleaseSafe builds.
- `--strict` makes each assumption that could hide a memory bug an error: ownership gaps, and calls that zct does not see into.
- `--all` checks every file given, without a `//@ check` line in each.
- With `--only memory --strict` and no error, the summary says what the run guarantees and what it rests on.
- `@memcpy` between parts of the same memory that may overlap is an error at the full level.

## Capabilities

### New Capabilities

- `memory-level`: what the level reports, what a clean strict run means, and what it rests on.

### Modified Capabilities

- `cli`: `--only`, `--strict` and `--all`.
- `contracts`: `@memcpy` must not overlap.

## Impact

- `src/cli.zig`, `src/check.zig`, `src/translate.zig` and the README, whose first example of use becomes this level.
- Without the options nothing changes but the `@memcpy` claim.
- Fifth of six changes. It comes after the four that make its promise true and quiet. `check-threads` then adds races to it; until then the summary says that threads are not covered.
- The names Claude picked are provisional; the design lists them under Provisional names.
