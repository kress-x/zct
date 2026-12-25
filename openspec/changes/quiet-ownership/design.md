# Design

## Context

See proposal.md for the reason, `evidence/sample.md` for the 30 errors and why each is false, and `evidence/stale.zig.txt` for the bugs that a looser rule would miss. By cause: 7 callees that only read, 6 arenas behind a parameter, 5 changes to another field, 3 values in an unfinished literal or block, 2 copied handles, 2 values whose tag says who owns them, 2 moves of bytes in place. Two are bugs and one is unclear.

## Goals / Non-Goals

**Goals:**
- At most 10 false alarms in a new random sample of 30 of the errors that are left.
- Each bug planted in the six projects, in code that zct reads, gives an error or a doubt. One that gives neither is a miss, to be named in the evidence.
- At most 2 doubts for each 100 checked functions. ⚠️ A guess at how many people still read.
- The 4 leaks of the trial, the 2 bugs of the sample and the past ownership bugs that zct finds today are still reported.

**Non-Goals:**
- No false alarm and no miss at once for every program. No checker can do that, so what zct cannot settle has to show.
- Code that no caller calls with a known allocator: it still counts as a general-purpose one.

## Decisions

### D1: A borrow ends with what it points at (Chris, 2026-12-25)

Rust forbids each change while a borrow lives, because it checks a function against the signatures of the others. zct sees their code, so it can ask what matters: is what the pointer was taken for still there? A change is one of four harms, from least to most:

| Harm | Example | Reported as |
|---|---|---|
| `written` | `self.full = true`, `p.* = 5` | nothing, but an error if it gives a union or optional another value while something points into its payload |
| `shuffled` | `@memmove` in a buffer, a callee that writes the elements of a slice | a doubt, but an error if what is still used is the result of filling the same buffer |
| `unsure` | a call through a function pointer, or of code zct does not have | a doubt |
| `ended` | `append`, `orderedRemove`, `remove`, a reader that fills its buffer | an error |

- Over "only what frees or moves the memory", the first plan: it misses all four bugs of `evidence/stale.zig.txt`.
- Over Rust's rule: 7 of the 30 errors are changes to another field or bytes in place, and none is a bug.
- What zct proves about values does not rest on the old rule. In each case under `tests/cases/` that writes a value through another name, the claim about it fails on its own, next to the conflict.
- Growing or emptying a container ends what it holds, not a pointer to the container itself.

### D2: What an unchecked function does, from its source (Claude's call)

A new pass walks the syntax tree of a callee that has no flow and says, for each parameter, the worst harm it does to what the parameter leads to. It follows locals and calls, and stops at what it cannot name, which is `unsure`. It takes for `ended`:

- a call of `free`, `destroy`, `realloc`, `remap` or `resize` of an allocator on what the parameter leads to;
- writing `.len` of a slice there, unless the new length is the old one plus something;
- writing `undefined` there, as `HashMap.remove` does to what it removes;
- a call through the `vtable` of a `std.Io.Reader` or `std.Io.Writer`, which may fill or drain its buffer;
- a method of a library container whose name says so, such as `clearRetainingCapacity`: a hash map marks its slots as free, which looks like any other write.

The result is kept for the run by function and type arguments, so the order of the threads does not show.

- Over translating these functions in full, the first plan: the translator follows each path to prove claims, which none of this needs.
- Over contracts by hand in `std_table.zig`: 6,275 of the calls that zct leaves unchecked on the six projects have no contract, to many different functions.
- ⚠️ The cost is unknown. Task 2.1 measures it.

### D3: Doubts (Chris, 2026-12-25)

A doubt has the text of the error it may be, and `may` in it. It does not change the exit status. By default zct only counts doubts, since a list on every run would be the noise this change removes. `ignore borrow` hides a doubt as it hides a conflict.

- A function that uses up a parameter on some paths only is a doubt if what decides is a part of that parameter, such as its tag, since the caller can know it too. Otherwise it stays an error.

### D4: Arenas from the callers (Claude's call)

The summaries go from callee to caller until nothing changes. This goes the other way: each `Allocator` parameter starts as "arena", and one call with another allocator turns that off for good.

### D5: A literal takes its parts at the end (Claude's call)

`flow.zig` emits the move of each field after the last field's value, as `catch-past-bugs` did for `arena.state`.

## Risks / Trade-offs

- [A real bug goes with the noise] → Task 4.1 replays the past bugs and reads each error that is gone and named one of them. Task 4.2 plants new ones.
- [Doubts become the new noise] → The goal above. Beyond it, the most common cause is read and closed first.
- [Reading library functions costs too much] → At most 1.5 times the instructions of `7168f5f`, or stop and show Chris.
- [The sample is one reader's judgment] → The verdicts are in `evidence/`, to be checked.

## Provisional names

- The change `quiet-ownership`, the word "doubt", the option `--doubts` and its values `count`, `note` and `error`.
- The harms `written`, `shuffled`, `unsure` and `ended`, and the file `src/effects.zig`.
