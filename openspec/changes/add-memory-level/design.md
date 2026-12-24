# Design

## Context

See proposal.md for the reason and `evidence/README.md` for the counts. Today zct has one level, and a file or a function opts in with `//@ check`.

## Goals / Non-Goals

**Goals:**
- `zct check --all --only memory` on the six projects takes at most half the time of the full check.
- A clean strict run is a claim that a random test tries to break.

**Non-Goals:**
- Making the level the default. Finding panics before they happen is what zct has over Rust.
- ReleaseFast. There an index out of bounds is a memory bug, so only the full level covers it.
- Rust's guarantee for a whole program. zct stays outside of the compiler, so unchecked code can still break a checked function's memory.

## Decisions

### D1: A level that leans on Zig's own checks (Claude's call)

Rust's promise is the same: no undefined behavior, but panics. A Zig build with safety checks traps on an index, an overflow, a wrong union field and `unreachable`. zct skips those claims and, past each, goes on as if it held, since the run has ended otherwise.

- ⚠️ Which operations trap in ReleaseSafe is from Zig's language reference and has to be tested for each claim zct has. Task 1.1 does.

### D2: Skipping claims, not hiding them (Claude's call)

The translation still makes the facts, but does not solve the claims. That saves the solver's time, which is most of a run on large functions.

### D3: Strict is an option of its own (Claude's call)

It also helps at the full level, for a project that wants no assumption at all. ⚠️ How many errors it gives on the six projects depends on `quiet-ownership`, which should close most of the 5,090 gaps.

## Risks / Trade-offs

- [The line after a clean run promises too much] → It names its limits, and task 3.1 runs random programs that pass under Zig's safe allocator.
- [Users take the memory level for all that zct does] → The summary line names the level.
- [The names of options pile up] → Four options in six changes. The names are open anyway, and Chris picks them together.

## Provisional names

- The change `add-memory-level`, the capability `memory-level`, `--only memory`, `--strict` and `--all`.
