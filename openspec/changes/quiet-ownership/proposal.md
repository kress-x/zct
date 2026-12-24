# Proposal

## Why

Of 30 ownership errors drawn at random from the six test projects, 27 are false alarms. A Zig programmer who gets nine wrong errors for each bug turns the tool off, while Rust's checker is trusted because its rules are the language's. The next changes make zct check more memory, which would multiply the noise.

## What Changes

- **BREAKING**: a borrow conflict is reported only if the change may end the memory that is borrowed: free it, move it, or switch the union or optional it is in. Changing another field, or the bytes in place, is no longer an error.
- `--borrows all` brings back today's rule, which is close to Rust's.
- zct reads what functions of the standard library, and functions it does not check, do to their arguments, instead of assuming it.
- An `Allocator` parameter counts as an arena if every caller zct sees passes one.
- A value in a literal or a block that is not finished yet still belongs to the function.
- A copied `Allocator`, `Io` or index borrows nothing.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `ownership`: which changes conflict with a borrow, what is known of unchecked functions, arenas behind parameters, unfinished literals, and copied handles.
- `cli`: the values of `--borrows`.

## Impact

- `src/ownership.zig`, `src/flow.zig`, `src/std_table.zig` and `src/cli.zig`.
- 221 of the 803 ownership errors on the six projects are borrow conflicts, and 468 are leaks.
- An `ignore borrow` comment that hides a conflict which is no longer reported becomes a warning, as the spec says today.
- Second of six changes. `own-items` and `add-memory-level` need it.
- The names Claude picked are provisional; the design lists them under Provisional names.
