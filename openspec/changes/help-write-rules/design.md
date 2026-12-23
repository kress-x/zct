# Design

## Context

See proposal.md for why. An error already states the claim, the known facts and a general hint such as "assert a bound at the start of the function". The rule itself is what is missing.

A script simulated the idea on zct's own source ([`evidence/`](evidence/README.md)): for each of 528 errors, a sample of 1,128, it added a guessed rule, ran zct again, and kept the rule if the error was gone and the function had no new one.

| Kind of error | Usable rule | Tried |
|---|---|---|
| index out of bounds | 25 | 181 |
| overflow | 17 | 123 |
| null unwrap | 9 | 109 |
| inactive union field | 5 | 30 |
| everything else | 6 | 85 |
| **all** | **62** | **528** |

Each usable rule moved a median of one new error to callers. The rules read well, such as `assert(offset <= text.len)` and `assert(floor <= facts.len)`. In 152 other cases only `assert(false)` worked, which says nothing: this is why a suggestion must be possible to meet. No loop invariant was found, though the script tried each claim before the loop around it only where no `assert` worked.

## Goals / Non-Goals

**Goals:**

- A suggestion is right when it is printed. A wrong one costs more trust than a missing one.
- `zct check` does not get slower.

**Non-Goals:**

- Writing to files. An agent or a person decides whether the function or its caller is wrong.
- Loop invariants, `ensures` lines and laws. The first found nothing in the simulation, and the others were not tried. They can follow once preconditions prove useful.
- An editor plugin.

## Decisions

### D1. A command of its own

`zct suggest` instead of notes in `zct check`: each guess checks a function again, and `zct check` has a time budget. The alternative was a flag, but the output differs too: suggestions, not errors.

### D2. Guess from the claim, then let the checker decide

The guesses for a claim, in order, at most 8, of which those that name a local cost nothing:

1. The claim in terms of parameters, since the solver has already replaced locals by what they stand for.
2. For `x + y <= n`, the form `x <= n - y`, and for `x - y >= 0`, the form `x >= y`, since an `assert` runs and must not overflow itself.
3. The claim as written in the source, when it names only parameters.
4. For an unwrap `x.?` or a union field `u.f`, `x != null` and `u == .f`.

A guess may compute, but not call: a call could change something, or cost more than an `assert` should. A guess whose own arithmetic may overflow is refused, so `x <= n - y` is followed by `y <= n and x <= n - y`.

Each guess is put after the asserts at the start of the body as if it stood there, and the function is checked again in memory. This is the checker that also decides `zct check`, so a suggestion cannot be more optimistic than a later check. A guess that names a local or does not parse is dropped before that.

### D3. A rule that no input meets is refused

`assert(false)` proves everything after it. After a guess passes, zct asks whether the function's preconditions with it contradict each other, with the check that `fix-false-alarms` adds. This change is therefore built after that one. When the solver cannot tell, the guess counts as possible only if it also finds values that meet it.

### D3b. A rule asks for no more than the code needs

The first version kept the first guess that passed D2 and D3: 127 suggestions on zct's own source. Each did what it said when applied in a copy. Then zct ran on real files with each suggestion as a test in its own code: of the 111 it reached, 14 were false for a call that works. All asked for something the function needs only on some paths, such as `f.level != null` after `if (f.level) |level| return level;`. An agent that pastes such a line breaks a working program, so two checks were added:

- **Does the function get there?** zct reads the tests around and before the claim, and puts them in front: `i == 0 or i <= xs.len`. If anything but a test decides it, there is no suggestion. A `try` is the exception, with a note: an error is rarely about the argument.
- **Is the claim false without the rule?** For integers, zct checks the function once more with the opposite of the guess, and the claim must be false on every path that makes it. For an optional or a union, no earlier assignment may name the field.

That leaves 96 suggestions, and of the 82 that ran, none was false.

### D4. `@compileLog` and not a new word

Kind writes a hole as `?name`. Zig already has a builtin that prints values during compilation and makes the build fail until it is removed, so `//@ @compileLog(i);` needs no new syntax. Its facts come from the same place as the note "known facts" of an error. A new word such as `show` was the alternative.

Each log is a term of its own, erased, whose type says nothing, so no proof after it can use it. For each integer `v` in a value it holds a hole that claims `v < v`, which holds only if the facts contradict each other, and so keeps `v` for the note. The checker records these holes and leaves them; they are read after the errors have their notes, so that what the solver learns from them changes no note. Facts that only the log itself claims, as an index in it does, are left out.

An error's notes mark a read of memory as `(earlier)` only when the facts also hold a newer one. A log knows which values are current, so it marks every old one.

### D5. Callers are part of the answer

A precondition moves the duty to callers, and half of the simulated suggestions gave some caller an error. Without the note, a reader could silence a real bug in a caller by adding a rule to the callee. ⚠️ Checking every caller for every guess may be slow in large projects; only guesses that passed D2 and D3 get this far.

## Risks / Trade-offs

- [Few errors get a suggestion] → One in eight in the simulation. Task 1.4 measures it again in the real command, and the command stays only if at least one error in ten gets one on zct's own source.
- [Slow] → A run on zct's own source takes at most 30 s on klap1-mac. ⚠️ Not measured: the script checked whole files again, about 1.5 s a guess, while the command checks one function.
- [An agent accepts every suggestion blindly] → The laws digest covers the preconditions of public functions, so a person sees them change.

## Results

`zct suggest` on zct's own source, klap1-mac, 2026-12-23:

| | Wanted | Found |
|---|---|---|
| Errors with a suggestion | 1 in 10 | 98 of 1,219, 1 in 12 |
| Time, five runs | at most 30 s | 2.8 s |
| Suggestions that remove the errors they name, each applied alone in a copy | all | 96 of 96 |
| New errors at calls, against the notes | the same | the same for all 96 |
| Copy with all 96 compiles | yes | yes |

⚠️ The first row misses the limit this plan set. With the first version it was 136 of 1,219, but one in eight of those was wrong. On TigerBeetle, which this was not tuned on, it is 284 of 2,824, 1 in 10. Task 1.4 stays open until Chris decides whether the command stays.

What limits it: most claims are about a local that a loop changes or a call returned, which no condition at the start can name.

The compile log, same machine and day:

| | Wanted | Found |
|---|---|---|
| Other messages that change when logs are put at random places, zct's own source, ten runs with 32,556 logs | 0 of 4,973 | 0 |
| The same on TigerBeetle, one run with 3,708 logs | 0 of 16,907 | 0 |
| Notes that are false when the code runs, three runs of zct with 4,758 of them compiled in | 0 of 4,290 reached | 9, all about `i -| max_parts` |

The 9 are what the spec allows: zct cannot read `-|`, so it prints the source, and `i` has changed since. The first version had 49 false of 1,935, which named old values as if they were current; D4 fixes that.

## Provisional names

The change `help-write-rules`, the capability `rule-suggestions`, the command `zct suggest`, the word `suggestion:` in its output, and its last line. `@compileLog` and `found compile log statement` are Zig's. In the code: `suggest.zig`, `Again`, `Trial`, `FunctionAt`, `Finding`, `Claim`, `Found`, `Suggestions`, `Escapes`, `Finder`, `guesses` `Log`, `Version`, `Known` and the roles `guess`, `possible` and `log`.
