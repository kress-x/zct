# Proposal

## Why

zct assumes one thread. Data races are the largest class of bug that Rust stops and zct does not see: a function where two threads add to one counter passes. Five of the six test projects start threads, in 63 places.

## What Changes

- A thread, a future or a group is a value that must be joined, awaited, cancelled or detached. Until then it borrows what it was given.
- Memory that two threads may use at once, and one may write, must be atomic or guarded by one lock at each access. zct finds out which lock from the code, without an annotation.
- A lock must be released on every path, once, and not taken twice.
- After taking a lock, zct forgets what it knew of the memory it guards, so no proof relies on a value another thread may have changed.
- `//@ shared` before a type says that code outside of what zct sees uses it from several threads, for libraries.

## Capabilities

### New Capabilities

- `threads`: starting and ending threads, shared memory, locks and atomics.

### Modified Capabilities

- `annotations`: the word `shared`.
- `zig-subset`: the README no longer says that zct assumes one thread, but what is left unseen.

## Impact

- A new `src/threads.zig` on the summaries of `src/ownership.zig`; `src/flow.zig`, `src/translate.zig`, `src/std_table.zig` and `src/annotations.zig`.
- Last of the six changes, and the least certain: a prototype comes first, and Chris sees its false alarms before the rest is built.
- The names Claude picked are provisional; the design lists them under Provisional names.
