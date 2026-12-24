# Design

## Context

See proposal.md for the reason and `evidence/README.md` for each missed bug, the prototype and its cost. Built-ins, labeled switches and fields outside the table raise `error.Unsupported` today, which also turns the ownership analysis off for that function.

## Goals / Non-Goals

**Goals:**
- zct finds ghostty `5e7714e71`, `966318548`, `a41248013` and `2d1f9cf10`, zls `d7b2f8e` and `80b8dd1`, and keeps the 23 it finds now.
- The 13 crashes and 4 leaks of the trial are still reported.

**Non-Goals:**
- Casts as unknown values. In the prototype they find no bug and take three times the memory on ghostty. `@ptrCast` would also break the rule that values of different types never share memory.
- `comptime` in a condition as any bool: 37 against 0.17 s on zigimg, and no bug found.
- A rule that destroying a struct needs the `deinit` of its fields: 9 reports, 9 false.
- The 20 bugs that stay missed. 9 of them are wrong logic, which only a written rule or a test can catch.

## Decisions

### D1: Generic functions without a caller get opaque types (Claude's call)

The rounds that check instances run first. When none is left, each checked generic function without an instance is queued once, its type parameters bound to an unknown type. So a function that has a real caller costs nothing more.

- Over guessing a type such as `u8`: a guess reports overflows that no caller can reach.
- This makes 1,033 of the about 1,100 new errors on the six projects. Libraries need it most, since their generic code often has no caller but their users.

### D2: Only built-ins without a cast (Claude's call)

The names are a fixed list in the spec. A built-in outside it stays an unsupported construct.

### D3: A labeled switch is a loop (Claude's call)

The translation already has loops whose back edge comes from a `continue`. The switch becomes the body of one, and the operand of `continue` is bound to the switch's value at the back edge. A labeled switch without a `continue` stays as it is, so it pays nothing.

- ⚠️ Not in the prototype. The find was measured on the source rewritten as `while (true)`.

### D4: Lengths from the standard library (Claude's call)

zct evaluates the constant from the source of std, which it reads already for declarations. Constants that depend on the target use 64 bits, as `usize` does.

- ⚠️ Not in the prototype. The find was measured with the number written in. Whether zct can evaluate `max_path_bytes`, a `switch` on the operating system, is unknown; the spec's unknown number covers that case.

### D5: The borrows of a literal's parts (Claude's call)

When a value goes into memory, `stored` in `src/ownership.zig` unites the loans of the value alone. It will unite those of its parts too. This is one line, and the spec of `add-zct-v1` asks for it already ("Structs that hold borrows").

### D6: `arena.state` moves the arena (Claude's call)

Without it, reading the field makes at least ten false leaks in ghostty and zls. Reading the state alone moves nothing; storing it does.

## Risks / Trade-offs

- [About 1,100 more errors, 10%, on the six projects] → 635 are claims zct cannot prove in code it did not check before. `//@ trusted` skips a function, as before.
- [More time and memory] → At most 1.5 times the instructions and memory of `2a169ca` on each of the six projects, over five runs.
- [A local that holds a type was read as a value in the first prototype, which crashed zct] → A case for it, and no crash on the six projects.
- [The borrows of literals add false reports] → 4 in the prototype, each true to the borrow rule. `//@ ignore borrow` with a reason skips one.

## Provisional names

- The change `catch-past-bugs`.
