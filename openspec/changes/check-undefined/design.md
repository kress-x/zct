# Design

## Context

See proposal.md for the reason and `evidence/README.md` for the prototype and its reports. The translation gives a local declared `= undefined` any value of its type (`anyValue`). `Local.unset` already follows an undefined local of a type with a struct rule until its first use.

## Goals / Non-Goals

**Goals:**
- zct finds the zigimg crash, the ghostty read, and all five planted reads of `evidence/undefined.zig.txt`.
- At most 10 false reports on the six projects.

**Non-Goals:**
- Proving that a callee fills a buffer. Rust makes the caller fill it with zeros first, or use `MaybeUninit`. Zig code passes undefined buffers to readers everywhere, so an error there would be noise.
- Which elements of an array a loop wrote. An array filled in part counts as written.

## Decisions

### D1: A mark on each place, kept by the translation (Claude's call)

`Local` gets the set of its paths that are still undefined, with the whole local as the root. The translation walks each path on its own, so a branch needs no merging. Where paths are merged after 200 statements, a place is undefined if it is on any of them.

- Over the ownership flow: that keeps only values that may hold a pointer, and knows no facts such as "this loop runs".

### D2: Loops (Claude's call)

After a loop, a place that its body sets is undefined if it was before the loop, except for arrays. If every iteration sets it, zct tries to prove that the loop ran once. This finds the zigimg crash. Without the exception for arrays, ten of the 15 reports would be false.

### D3: New allocations use the owner that `ownMemory` keeps (Claude's call)

Only a `const` that nothing else points at has one, so nothing else can have written the memory. ⚠️ Not in the prototype; its reports on the six projects are unknown.

## Risks / Trade-offs

- [A variable that is set whenever another has some value gives a false report] → One on the six projects, in zls's `config_gen.zig`. An initial value fixes it, as in Rust.
- [Elements and allocations add false reports] → Task 2.3 reads each new one, and task 2.2 leaves allocations out if more than 10 are false.
- [More time] → At most 1.1 times the instructions of `7168f5f` on each of the six projects.

## Provisional names

- The change `check-undefined` and the capability `undefined-memory`.
