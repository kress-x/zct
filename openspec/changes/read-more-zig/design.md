# Design

## Context

See proposal.md for the reason and `evidence/README.md` for the counts. An unread construct raises `error.Unsupported`, which ends the path and turns the ownership analysis off for the function.

## Goals / Non-Goals

**Goals:**
- At most 2,000 places that zct cannot read on the six projects, from 4,122, without counting pointer casts that lack a comment as read.
- No crash or hang, and at most 1.5 times the instructions and memory before this change on each project.

**Non-Goals:**
- Facts about floats. Nothing proves `x < 1.0`.
- `inline` loops, `@typeInfo` and code made at compile time. That needs a compile-time evaluator, a change of its own.
- 32-bit targets: `usize` stays 64 bits, and `--target` with another width is an error.

## Decisions

### D1: One branch when the target decides (Claude's call)

zct already evaluates constants, and `catch-past-bugs` made it read a `switch` on the system for `max_path_bytes`. The same evaluator gets `builtin` from the target.

### D2: Unknown compile-time conditions keep one value (Claude's call)

The condition is bound once per function, by its text, and its truth goes into the facts like that of any bool. A second test of it then takes one branch only.

- Over any bool at each place: that took 200 times longer on zigimg. ⚠️ How much this saves is not measured; task 1.2 does it first.

### D3: Pointer casts need a reason, for each statement (Claude's call)

This is Rust's `unsafe` block: small, visible and counted. It follows `ignore borrow`, which Chris asked for with a reason.

- Over reading every cast in silence: `@ptrCast` breaks the rule that values of different types never share memory, so each one could make a proof wrong.
- Over `trusted` alone: that leaves the whole function unchecked for one line.

## Risks / Trade-offs

- [More code read finds more false ownership errors] → `quiet-ownership` comes first, and task 4.2 reads 30 of the new ones.
- [A comment that covers a wrong cast makes later proofs wrong] → As with `trusted`: it is named in each run.
- [The digest] → `ignore cast` lines go into the laws digest, as each takes something on trust.

## Provisional names

- The change `read-more-zig`, `ignore cast`, `--target`, and "trusted cast" in the summary line.
