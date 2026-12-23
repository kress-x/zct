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

The guesses for a claim, in order, at most 8:

1. The claim in terms of parameters, since the solver has already replaced locals by what they stand for.
2. For `x + y <= n`, the form `x <= n - y`, and for `x - y >= 0`, the form `x >= y`, since an `assert` runs and must not overflow itself.
3. The claim as written in the source, when it names only parameters.
4. For an unwrap `x.?` or a union field `u.f`, `x != null` and `u == .f`.

Each guess is put in front of the function's body as if it stood there, and the function is checked again in memory. This is the checker that also decides `zct check`, so a suggestion cannot be more optimistic than a later check. A guess that names a local or does not parse is dropped before that.

### D3. A rule that no input meets is refused

`assert(false)` proves everything after it. After a guess passes, zct asks whether the function's preconditions with it contradict each other, with the check that `fix-false-alarms` adds. This change is therefore built after that one. When the solver cannot tell, the guess counts as possible only if it also finds values that meet it.

### D4. `@compileLog` and not a new word

Kind writes a hole as `?name`. Zig already has a builtin that prints values during compilation and makes the build fail until it is removed, so `//@ @compileLog(i);` needs no new syntax. Its facts come from the same place as the note "known facts" of an error. A new word such as `show` was the alternative.

### D5. Callers are part of the answer

A precondition moves the duty to callers, and half of the simulated suggestions gave some caller an error. Without the note, a reader could silence a real bug in a caller by adding a rule to the callee. ⚠️ Checking every caller for every guess may be slow in large projects; only guesses that passed D2 and D3 get this far.

## Risks / Trade-offs

- [Few errors get a suggestion] → One in eight in the simulation. Task 1.4 measures it again in the real command, and the command stays only if at least one error in ten gets one on zct's own source.
- [Slow] → A run on zct's own source takes at most 30 s on klap1-mac. ⚠️ Not measured: the script checked whole files again, about 1.5 s a guess, while the command checks one function.
- [An agent accepts every suggestion blindly] → The laws digest covers the preconditions of public functions, so a person sees them change.

## Provisional names

The change `help-write-rules`, the capability `rule-suggestions`, the command `zct suggest`, the word `suggestion:` in its output, and its last line. `@compileLog` and `found compile log statement` are Zig's.
