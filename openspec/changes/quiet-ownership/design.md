# Design

## Context

See proposal.md for the reason and `evidence/sample.md` for the 30 errors and why each is false. By cause: 7 callees that only read, 6 arenas behind a parameter, 5 changes to another field, 3 values in an unfinished literal or block, 2 copied handles, 2 values whose tag says who owns them, 2 moves of bytes in place. Two are bugs and one is unclear.

## Goals / Non-Goals

**Goals:**
- At most 10 false alarms in a new random sample of 30 of the errors that are left.
- The 4 leaks of the trial, the 2 bugs of the sample and the past ownership bugs that zct finds today are still reported.

**Non-Goals:**
- Memory whose owner depends on a tag, as in `switch (buffer.type) { .static => gpa.free(...) }`. 27 of the 803 errors are of this kind.
- Code that no caller calls with a known allocator: it still counts as a general-purpose one.

## Decisions

### D1: Only changes that end the memory are conflicts (⚠️ Chris decides)

Rust forbids every change through another name, since its compiler relies on that. Zig's does not, so in Zig such a change is no memory bug as long as the memory stays where it is. The rule by default then finds each dangling pointer and nothing else.

- Chris decided on 2026-12-23 that skipping a conflict always needs a reason. This does not skip conflicts, it narrows what is one, so it is his call.
- Over keeping today's rule by default: 7 of the 30 errors are changes to another field or bytes in place, and none is a bug.
- ⚠️ The facts of "Unique allocations" may lean on today's rule. Task 1.1 checks that before anything else changes.

### D2: Flows for unchecked functions (Claude's call)

`flow.zig` needs the types that the translation finds, so the translation runs on these functions too, without solving claims. A function gets a flow only when checked code reaches it, and only its `Summary` is kept.

- Over more contracts by hand in `std_table.zig`: 6,275 of the calls that zct leaves unchecked on the six projects have no contract, to many different functions.
- ⚠️ The cost is unknown. The standard library is large, so task 2.1 measures it first.

### D3: Arenas from the callers (Claude's call)

The summaries already go from callee to caller until nothing changes. This goes the other way: each `Allocator` parameter starts as "arena", and one call with another allocator turns that off for good.

### D4: A literal takes its parts at the end (Claude's call)

`flow.zig` emits the move of each field after the last field's value, as `catch-past-bugs` did for `arena.state`.

## Risks / Trade-offs

- [A real bug goes with the noise] → Task 4.1 replays the past bugs and reads each error that is gone and named one of them.
- [Translating library functions costs too much] → At most 1.5 times the instructions of `7168f5f`. Beyond that, only the functions that take a pointer to something the caller still uses.
- [The sample is one reader's judgment] → The verdicts are in `evidence/sample.md`, to be checked.

## Provisional names

- The change `quiet-ownership` and the option value `--borrows all`.
