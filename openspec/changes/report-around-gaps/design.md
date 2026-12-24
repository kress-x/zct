# Design

## Context

See proposal.md for the reason, `evidence/real-projects/README.md` for the trial and `evidence/README.md` for the prototype. Today the first unread construct raises `error.Unsupported`, which ends the translation of the whole function. Nothing that was translated reaches the prover.

## Goals / Non-Goals

**Goals:**
- A function with an unread construct loses only what comes after the construct.
- The two false alarms of the trial and the missing contracts are gone, and no real bug with them.

**Non-Goals:**
- Reading more constructs, such as `comptime` (500 functions) and `@ptrCast` (337). The "go on" prototype treats each of them as an unknown value, which is close to reading them badly, and finds one more of 50 past bugs. Better ways to read them are a change of their own.
- Generic functions that no checked code calls, and functions declared in the body of another. zct still skips them.
- Reporting the bugs of the trial to their projects, which Chris decides.

## Decisions

### D1: End the path, not the function (Claude's call)

The statement that fails becomes the end of its path, as code after `unreachable` is, without a claim of its own. What was translated before it stays.

- Over going on with an unknown value: 22 against 23 past bugs of 50, while zigimg takes 0.35 against 39.81 s, since each unread test makes two paths.
- The state of a statement that ended half-way must go: the prototype crashed on that. The code of a callee that zct reads in place still falls back to the call's contract, as today.
- Each construct is reported once, however many paths reach it.

### D2: No ownership errors in such a function (Claude's call)

As today. The analysis reads the whole function, so past the construct it guesses. The prototype adds 564 ownership errors to the six projects; the ones looked at are mostly false, and none of the bugs it finds is among them. ⚠️ How many are true was not counted.

### D3: False alarms

- The analysis takes `p.deinit()` for the end of `p`, not of `p.*`. The value and the allocation become two resources, as for a struct with a `deinit` of its own.
- ⚠️ `flow.zig` takes a `return` for an error if it is an `error.Name` literal or its type is an error set. The type of a name inside a set is probably unknown there. Task 2.2 confirms the cause first.

### D4: Contracts

They go into `std_table.zig` as `ensures` lines. Each is tested against the real function with random input, so that a wrong contract cannot hide a bug. `parseInt` and `math.cast` return any value of their type, so they need none.

## Risks / Trade-offs

- [More errors on code zct reads badly: 1,845 more on the six projects without ownership, against 8,224 today] → They are errors that zct already reports in functions it can read. `//@ trusted` skips a function, as before.
- [Time and memory: ghostty takes 3.98 against 1.24 s, and 3.7 GB against 0.56 GB in the prototype] → At most twice the time and twice the memory on each of the six projects, over five runs. If that fails, zct stops at a fixed number of paths in such a function and says so.
- [An error zct reports now could disappear] → Tests compare the errors on the six projects before and after. The only ones that may go are the two false alarms and what the contracts prove, and each is read.

## Provisional names

- The change `report-around-gaps`.
- "Unread construct" for one that zct reports as unsupported.
