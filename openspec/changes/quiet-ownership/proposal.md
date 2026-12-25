# Proposal

## Why

Of 30 ownership errors drawn at random from the six test projects, 27 are false alarms. A Zig programmer who gets nine wrong errors for each bug turns the tool off. Loosening the rule alone is no way out: `evidence/stale.zig.txt` has four bugs where the memory stays in place and only the value a pointer was taken for is gone. The next changes make zct check more memory, which would multiply the noise.

## What Changes

- **BREAKING**: a borrow conflict is reported when what a pointer or slice points at ends: its memory is freed or moves, its item leaves its container, its buffer is filled again, or its union or optional gets another value. Changing another field, or the same place through another name, is no longer an error.
- zct reads what functions of the standard library, and functions it does not check, do to their arguments, instead of assuming the worst.
- What zct cannot settle is a doubt: no error, but counted on every run. `--doubts note` lists them and `--doubts error` makes them errors.
- An `Allocator` parameter counts as an arena if every caller zct sees passes one.
- A value in a literal or a block that is not finished yet still belongs to the function.
- A copied `Allocator`, `Io` or index borrows nothing.
- The plan measures both sides: false alarms in a random sample, and bugs planted in real code that zct misses.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `ownership`: what ends a borrow, doubts, what is known of unchecked functions, arenas behind parameters, unfinished literals, and copied handles.
- `cli`: the option `--doubts`.
- `diagnostics`: the doubts in the summary line.

## Impact

- `src/ownership.zig`, `src/flow.zig`, `src/cli.zig`, and a new file for what unchecked functions do.
- 221 of the 803 ownership errors on the six projects are borrow conflicts, and 468 are leaks.
- An `ignore borrow` comment that hides a conflict which is no longer reported becomes a warning, as the spec says today.
- Second of six changes, built first at Chris's request on 2026-12-25. `own-items` and `add-memory-level` need it.
- The names Claude picked are provisional; the design lists them under Provisional names.
