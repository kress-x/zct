# Proposal

## Why

zct was tried on six public Zig projects on 2026-12-24. It found 13 crashes and 4 leaks in their current code, but it stops at the first construct it cannot read and then hides every other error of that function, on 30% of the functions. It also calls two common patterns of correct code wrong.

## What Changes

- An unread construct ends only its own path. zct reports the overflows, indexes and other claims it cannot prove on the rest of the function, and each other construct it cannot read.
- `arena.deinit(); gpa.destroy(arena);` is no longer a double free.
- `return ReadError.InvalidData;`, an error named through its error set, runs the `errdefer`s, so it is no longer reported as a leak.
- zct knows the bounds of what more of `std.mem` returns: `startsWith`, `endsWith`, `find` and its variants, and `trim` and its variants. Zig 0.17.1 renamed `indexOfScalar` to `findScalar`, and zct knows only the old name.
- No syntax, command or option changes. Code with constructs zct cannot read gets more errors than before.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `zig-subset`: what zct reports of a function with an unread construct, and the table of the standard library.
- `ownership`: an arena made with `create`, and errors named through their set.

Both come from `add-zct-v1`, which is built but not archived, so this change is archived after it.

## Impact

- `src/translate.zig`, `src/flow.zig`, `src/ownership.zig` and `src/std_table.zig`.
- More time and memory on code with many unread constructs. The prototype takes 3 times as long on ghostty and 7 times the memory; the design sets limits.
- `evidence/real-projects/` describes unreported bugs in other people's projects, so it stays in this private repository.
- The names Claude picked are provisional; the design lists them under Provisional names.
