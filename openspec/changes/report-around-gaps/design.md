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

- Over going on with an unknown value: 23 against 24 past bugs of 50, while zigimg takes 0.35 against 39.81 s, since each unread test makes two paths.
- The state of a statement that ended half-way must go: the prototype crashed on that. The code of a callee that zct reads in place still falls back to the call's contract, as today.
- Each construct is reported once, however many paths reach it.

- A few functions have so many paths that they cost more than all others together, such as `prepareHeader` of http.zig. So zct stops after 2,000 statements once a construct ended a path, which cuts 10 functions of the six projects short. Without the limit ghostty took 3,557 against 576 MB. Limits of 200 to 1,600 were tried too, and find fewer errors for little time.
- The default of a field may be code of another file. zct then reported an error at a place of the wrong file, 20 times in the six projects. It now names the statement that uses the default.

### D2: No ownership errors in such a function (Claude's call)

As today. The analysis reads the whole function, so past the construct it guesses. The prototype adds 564 ownership errors to the six projects; the ones looked at are mostly false, and none of the bugs it finds is among them. ⚠️ How many are true was not counted.

### D3: False alarms

- The analysis took `p.deinit()` for the end of `p`, not of `p.*`, when `deinit` takes its value and not a pointer, as `ArenaAllocator.deinit` does. The value and the allocation are now two resources, as they were for a `deinit` that takes a pointer.
- An error named through its set, such as `ReadError.InvalidData`, had an unknown type, so its `return` was no error path. It is now the same value as `error.InvalidData`, also through an alias, a set declared in the function, and the sets of `std`.

### D4: Contracts

They go into `std_table.zig` as `ensures` lines. Each is tested against the real function with random input, so that a wrong contract cannot hide a bug. The test's code is written from the table's lines, so it tests what zct assumes and no copy.

- Those of `startsWith`, `endsWith` and `findPos` say `or`, which the table could not say before: zct crashed on it, since it looked for the table among the files of the run.
- The trims also say what their result borrows from. In the table, a function counts as one that zct knows, so without this a use after free would have gone unnoticed and without a note.
- A precondition that calls `startsWith` or `endsWith` is now claimed at each call. Before, zct noted that it does not check it. It cannot prove `startsWith(u8, "/", "/")` yet, which gives 28 errors in the tests of zls.
- `parseInt` and `math.cast` return any value of their type, so they need none.

## Risks / Trade-offs

- [More errors on code zct reads badly: 1,845 more on the six projects without ownership, against 8,224 today] → They are errors that zct already reports in functions it can read. `//@ trusted` skips a function, as before.
- [Time and memory: ghostty takes 3.98 against 1.24 s, and 3.7 GB against 0.56 GB in the prototype] → At most twice the time and twice the memory on each of the six projects, over five runs. The limit of D1 keeps to that.
- [An error zct reports now could disappear] → Tests compare the errors on the six projects before and after. The only ones that may go are the two false alarms and what the contracts prove, and each is read.

- [One very long function crashes zct] → Old: it recurses once per statement, and 10,000 in a row exhaust the stack, before this change too. Not fixed here.

## Provisional names

- The change `report-around-gaps`.
- "Unread construct" for one that zct reports as unsupported.
