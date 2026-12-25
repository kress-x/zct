# Design

## Context

See proposal.md for the reason, `evidence/sample.md` for the 30 errors and why each is false, and `evidence/stale.zig.txt` for the bugs that a looser rule would miss. By cause: 7 callees that only read, 7 arenas behind a parameter, 5 changes to another field, 3 values in an unfinished literal or block, 2 copied handles, 2 values whose tag says who owns them, 2 moves of bytes in place. One is a bug and one is unclear.

## Goals / Non-Goals

**Goals:**
- At most 10 false alarms in a new random sample of 30 of the errors that are left.
- Each bug planted in the six projects, in code that zct reads, gives an error or a doubt. One that gives neither is a miss, to be named in the evidence.
- At most 2 doubts for each 100 checked functions. ⚠️ A guess at how many people still read.
- The 4 leaks of the trial, the bug of the sample and the past ownership bugs that zct finds today are still reported.

**Non-Goals:**
- No false alarm and no miss at once for every program. No checker can do that, so what zct cannot settle has to show.
- Code that no caller calls with a known allocator: it still counts as a general-purpose one.

## Decisions

### D1: A borrow ends with what it points at (Chris, 2026-12-25)

Rust forbids each change while a borrow lives, because it checks a function against the signatures of the others. zct sees their code, so it can ask what matters: is what the pointer was taken for still there? A change is one of five harms, from least to most:

| Harm | Example | Reported as |
|---|---|---|
| `written` | `self.full = true`, `p.* = 5` | nothing, but an error if it gives a union or optional another value while something points into its payload |
| `shuffled` | `@memmove` in a buffer, a callee that writes the elements of a slice | a doubt, but an error if what is still used is the result of filling the same buffer |
| `unsure` | a call through a function pointer, or of code zct does not have; `pop`, `toOwnedSlice` or a smaller `len`, which take only the last items | a doubt |
| `removed` | `remove` of a hash map: one item is gone, zct cannot tell which, and the others stay | an error for a pointer to an item, a doubt for an iterator |
| `ended` | `append`, `orderedRemove`, `free`, `deinit` | an error |

- Over "only what frees or moves the memory", the first plan: it misses all four bugs of `evidence/stale.zig.txt`.
- Over Rust's rule: 7 of the 30 errors are changes to another field or bytes in place, and none is a bug.
- A reader or a writer that goes on is `shuffled` with the mark that it fills a buffer, so what an earlier call gave back is an error and any other slice of the buffer is a doubt.
- What zct proves about values does not rest on the old rule. In each case under `tests/cases/` that writes a value through another name, the claim about it fails on its own, next to the conflict.
- A value without a name whose address code takes, as in `makeRow().all()`, ends with the block around its statement, since Zig code relies on that. ⚠️ The language reference does not say so.
- Growing or emptying a container ends what it holds, not a pointer to the container itself.

### D2: What an unchecked function does, from its source (Claude's call)

`src/effects.zig` walks the syntax tree of a callee that has no flow. It says what happens to each place that a parameter leads to, named by its path, such as `*.items.*`, and which of them the result holds, and in which field. It follows locals, captures and calls, and goes round recursive functions until nothing changes. These end what they are given:

- `free`, `destroy`, `realloc`, `remap` or `resize` of an allocator;
- another `.len` for a slice, unless it is the old one plus something or `capacity`;
- `undefined`;
- the methods of the library's containers, by name, since what they do inside is one memory to zct.

What it cannot follow:

- A callee without source, or with something it cannot name, may change what it gets and what is beyond, but frees only what is beyond, as the ownership gaps already assume.
- What such a callee returns may point into its arguments, if the types allow that. A conflict that rests on this alone is a doubt and says `may still borrow`. If zct cannot read the type of the result, it stays the ownership gap that the summary counts already.
- What implements a reader, a writer or `std.Io` fills or drains the buffers it gets, and frees nothing of its callers'. It keeps something only where the types ask for it, as the names in a list of directory entries.
- A callee keeps an argument where its source stores it. This narrows the old rule, that a method keeps each argument of a generic type. For the other parameters it only means no leak: as borrows they gave some 50 errors about cycles in `build.zig` files.
- The cycle rule does not look at what an unchecked callee gives back: what the library links up, it also takes apart.

The result is kept for the run by function and type arguments, so the order of the threads does not show.

- Over translating these functions in full, the first plan: the translator follows each path to prove claims, which none of this needs.
- Over contracts by hand in `std_table.zig`: 6,275 of the calls that zct leaves unchecked on the six projects have no contract, to many different functions.
- Measured: 1.06 times the instructions of `7168f5f` over the six projects (`evidence/README.md`).
- An `Allocator`, a `std.Io`, a file and a value without pointers borrow nothing from where they are copied from, so this pass drops them too.

### D3: Doubts (Chris, 2026-12-25)

A doubt has the text of the error it may be, and `may` in it. It does not change the exit status. By default zct only counts doubts, since a list on every run would be the noise this change removes. `ignore borrow` hides a doubt as it hides a conflict.

- A function that uses up a parameter on some paths only is a doubt if what decides is a part of that parameter, such as its tag, since the caller can know it too. Otherwise it stays an error.

### D4: Arenas from the callers (Claude's call)

The summaries go from callee to caller until nothing changes. This goes the other way: each `Allocator` parameter of a function that something calls starts as "arena", and one call with another allocator turns that off for good. What a call passes is one of four things: the allocator of an arena, a general-purpose one, a parameter of the caller, or something that zct cannot tell. Only the last two differ for a parameter that is named an arena: a general-purpose allocator takes it that name, and not knowing does not. The name decides what zct cannot see: `gpa` and the allocators of `std.heap` are general-purpose.

A caller that zct reads in part still counts, since a call that it misses could be the one with a general allocator. zct then goes by the names in the source. If it cannot tell the type of a method's receiver, each checked function of that name counts as called.

### D5: A literal takes its parts at the end (Claude's call)

`flow.zig` emits the move of each field after the last field's value, as `catch-past-bugs` did for `arena.state`.

- A value that turns out to be an error has no parts, so nothing leaks there.
- A `deinit` on a value whose type zct cannot read frees some part of it. zct reports no leak of that value, and no use after it.

### D6: Containers that grow in place (Claude's call, added in task 4.2)

An empty container owns nothing, so zct made no resource for one that starts empty in a field, and missed the leak once something was added. Planted bugs showed it. The first growth now makes the resource, and the summary of a function names the parts of its parameters that it grows. What an arena gets its own memory from, its `child_allocator`, is no arena's.

- Over a resource for each empty container from the start: nothing has to free an empty one, so that would report leaks of nothing.
- This is more than the proposal asked for, since it finds more bugs and removes no false alarm.

## Risks / Trade-offs

- [A real bug goes with the noise] → Task 4.1 replays the past bugs and reads each error that is gone and named one of them. Task 4.2 plants new ones.
- [Doubts become the new noise] → The goal above. Beyond it, the most common cause is read and closed first.
- [Reading library functions costs too much] → At most 1.5 times the instructions of `7168f5f`, or stop and show Chris.
- [The sample is one reader's judgment] → The verdicts are in `evidence/`, to be checked.

## Provisional names

- The change `quiet-ownership`, the word "doubt", the option `--doubts` and its values `count`, `note` and `error`.
- The harms `written`, `shuffled`, `unsure`, `removed` and `ended`, and the file `src/effects.zig`.
- In the code: `Does`, `Change`, `Given`, `Place`, `Holds`, `Search`, `Walk`, `Loan.maybe`, `Loan.filled`, `Loan.iterates`, `Arg.handle`, `Origin`, `Unread`, `Regions`, `bindName`, `Use.grown` and `Arg.within`.
