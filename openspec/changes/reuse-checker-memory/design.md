# Design

## Context

See proposal.md for the reason. All numbers are of 2026-12-23 on klap1-mac, checking zct's own source at `7ef2fdc` with `//@ check` on every file (1,041 functions). Other work ran on the machine, so times moved a lot; instruction counts and peak memory did not.

What the unchanged zct does there:

- `check.zig` gives `arith.prove` the arena of the function as the place for its temporary data, so none of it is freed before the function ends.
- The array of terms grows in that arena, and each time it moves, the old copy stays. In the largest function those copies were about half of what was left after the first fix.
- 20.5 of 57.6 million evaluations repeat a term in the environment it was already evaluated in.
- `prove` runs 49,275 times and calls `decide` 349,922 times, mostly on one fact that says nothing about numbers. Each call clears an entry for every atom of the function.

## Goals / Non-Goals

**Goals:**

- The requirements in specs/check-memory, with no new option.

**Non-Goals:**

- Using more cores, which is `add-escalation-engine`.
- An interaction-net runtime. HVM1 and HVM2 were measured on zct's terms and lost to this evaluator.
- Faster translation and ownership checks. They are now the largest parts, and no HVM trick applies to them.

## Decisions

The prototype took these steps one after the other. Each printed the same bytes as before.

| Step | Instructions | Peak memory |
|---|---|---|
| Before | 68.5 G | 6.56 GB |
| D1 temporary memory of the prover | 66.1 G | 2.66 GB |
| D2 empty facts, columns kept | 65.0 G | 2.45 GB |
| D3 values kept for each term | 62.8 G | 2.18 GB |
| D4 one value for a call, constants made once | 60.5 G | 1.93 GB |
| D5 warm arena, smaller values | 60.3 G | 1.74 GB |
| D6 arrays outside the arena, leaves once | 59.8 G | 1.08 GB |
| D7 implied arguments | 58.7 G | 1.05 GB |
| D8 small numbers | 55.9 G | 1.02 GB |

Together: 18% fewer instructions, and a median processor time of about 4.3 s instead of 5.8 s over 10 runs of each in turn on a busy machine. The benchmark stays far below its budget; it is too short to show a difference on that machine. All choices are Claude's call.

### D1. The prover's memory ends with the proof

`prove` works in an arena of its own that is emptied, not freed, when it returns. What it returns is still allocated in the function's arena. This is HVM's rule that a node is free once it is used.

### D2. Facts that say nothing are not tried

A goal with no atoms tries each group of facts alone. A fact that holds whatever its atoms are cannot contradict anything, so it starts no group. This leaves 105,100 of the 349,922 calls of `decide`. The column of each atom is set where the atom is related to the goal and cleared the same way, so a call no longer touches every atom of the function.

### D3. Each term keeps its last value

`Core` keeps, for each term that is not a leaf, the last environment it was evaluated in and the value. The same environment gives the value again. An array with an entry for each term needs no hashing. A table of all pairs of term and environment would find more, but it would cost a lookup on every evaluation.

### D4. A call makes one value

A call with a head that cannot reduce evaluates all its arguments and makes one value, not one for each argument. Kind and Bend get the same by compiling definitions. Built-ins, sorts and variables have one value each.

### D5. Small values in warm memory

`Value` goes from 64 to 32 bytes: large integers and the rarer heads go behind a pointer, and the names of binders are read from the term. Up to 256 MB of the arena stays for the next function of the file, so it writes to pages the process already has.

### D6. Growing arrays live outside the arena

The arrays with an entry for each term use the general allocator, and the next function uses them again. Sorts, built-ins, small integers and the nearest variables are one term each.

### D7. Implied arguments are not compared

In `value(A, P, s)`, the type of `s` fixes `A` and `P`, so two calls with the same `s` are the same value. `convertible` then skips the first arguments of `len`, `fst`, `snd`, `value`, `proof`, `load`, `at`, `slice` and `atArray`. This is what Kind does with erased arguments. The arithmetic procedure may only skip them when the later arguments are exactly the same. When it also skipped them for arguments that may be equal, it related lengths of slices of different types, and counterexamples got worse.

That this is sound rests on both calls being well typed, which the checker makes sure of before it compares ⚠️. Task 2.4 tests it for each built-in.

### D8. Small numbers take a short path

Numbers stay 256 bits wide. A product of factors that fit 64 bits is computed in 128, and the common factor of a row stops at 1.

### Tried and left out

- **Lazy arguments (HVM1):** skipping arguments that the result type does not mention, and proofs, saved 0.2% of the instructions. Most arguments are used.
- **Remembering compared pairs:** hits were rare, because the pairs are of new values.
- **Union-find over equal values (Bend 2):** it avoided 81% of 551,483 comparisons in the arithmetic procedure and saved no time, because the comparisons take about 1% of the run.
- **Optimal sharing inside functions (HVM1):** it helps heavy computation, such as `not` applied a million times, which no checked code does. It stays with the evaluator comparison.

## Risks / Trade-offs

- [A kept value is wrong in a new place] → The key is the environment itself, and environments never change once made. The tests compare output before and after.
- [Sharing values gives two names to one] → `named_values` finds names by pointer. No message changed in zct's own source, in 602 functions of 18 standard library files, or in the tests.
- [Warm memory adds up with threads] → At most 256 MB for each thread. `add-escalation-engine` limits the total in its own spec.
- [Sampling misleads on macOS] → The profiler that signals gave blamed page faults on the code that met them, 12% where a clock showed 1%. Use the phase clock, instruction counts and peak memory.

## Provisional names

The change `reuse-checker-memory`, the capability `check-memory`, and in code `Warm`, `implied`, `evaluated`, `Leaves` and `vacuous`.
