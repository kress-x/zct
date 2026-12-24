# Design

## Context

See proposal.md for why. The solver, `src/arith.zig`, decides linear facts by Fourier-Motzkin elimination and treats `a * b` as a variable of its own. It takes only the facts that share a variable with the claim. Both choices keep it fast: a typical question takes about 1 µs.

A prototype of all three fixes is in [`evidence/`](evidence/README.md). Everything below was measured with it unless marked ⚠️.

## Goals / Non-Goals

**Goals:**

- No cost for a goal that is proven today: each new step runs only after the existing procedure fails.
- No new way to accept a wrong program.

**Non-Goals:**

- All of nonlinear arithmetic, which no procedure decides. Products of three variables and facts that need two products multiplied stay unproven.
- `x ^ x == 0` and `x | y <= 15`, the other two gaps found against Z3. No code that was checked needs them.
- An SMT solver. Z3 would find these proofs too, but it is a 34 MB library and slower on zct's goals.

## Decisions

### D1. Products are multiplied out, with their factors in one order

`(x + 1) * y` becomes `x * y + y`, and `y * x` becomes `x * y`, so that both sides of a claim name the same products. Only products left over are variables of their own. A product that would give more than 16 parts stays as it is. The number that finds equal values quickly (`shape`) must agree, so a product's is the product of its factors', scaled so that multiplying out keeps it.

### D2. When a claim about a product fails, multiply pairs of facts

Two facts that say `p >= 0` and `q >= 0` give `p * q >= 0`. From `x < w` and `y < h` alone that yields `y * w + x < h * w`. zct does this only when the goal is unproven, has no counterexample, and has a product among its variables:

1. Take the claim, the facts that mention its variables, and the facts that mention the factors of its products. No others.
2. Multiply each pair of facts about factors, and keep the results that the values found so far break. The others would not help.
3. Try again, at most twice with 24 new facts each, and within a tighter limit on the solver's work.

Checking against the values found so far keeps the number of new facts small. The alternatives were fixed bounds only (`a <= 255`, `b <= 255` give `a * b <= 65025`), which prove the overflow cases but not the grid index, and all pairs at once, which outgrows the solver's limits.

A product of two true facts is true, so a proof stays a proof.

The prototype used all facts related through others, and 4 rounds. Measured over seven large files of Zig's library and zct's own source, near facts alone prove more goals, 637 against 552, in a quarter of the time: with all facts the solver mostly ran into its limits. `std/crypto/argon2.zig` went from 0.04 to 0.42 s with all facts, and to 0.09 s with the near ones.

Values that break a claim about a product must also satisfy the facts about its factors. They did not always before this change, which task 1.3 found: a note could say `z = 0` where the code tested `z < 0`.

### D3. After a failure, ask whether the path is possible at all

When a goal is unproven, each group of facts that share variables is checked for a contradiction. Claims of the program that zct had to assume are left out, so that one reported error does not silence the next. An `assert` is not left out: Zig panics there, and zct reports the `assert` itself.

Checking all facts for every failure made zct 15% slower on its own source. zct therefore remembers how many of the first facts are known to agree, and starts only from the newer ones, which costs nothing measurable.

Task 2.2 asked which paths this calls impossible. With and without the check, zct's own source and Zig's library differ in one error of 10,583, and TigerBeetle's in none. The one is `heap[min] < nodes.len` at `std/compress/flate/Compress.zig:1086`, on the path where `r < heap.len` and `l >= heap.len` with `r = l + 1`: no run gets there. There is no sample to draw, because that is the whole list.

This is not part of `prove`, since its tests and the spec say that unrelated facts play no role there.

### D4. A field write keeps the fields beside it

The fields of one struct do not overlap, so after `self.len += 1` the field `self.buf` is the value it was. `memoryWrite` used to state that as a fact for each integer field. The prototype did the same for the lengths of slices, with seven or so binders each, and was too slow.

zct already remembers what it has read through a pointer, for each version of memory. So `memoryWrite` now hands over what it remembers of each field that was not written, whatever its type: the later read gives the same value, and no fact is needed. Two cases still need one: an integer field that the code has not read, and the fields of a struct in a slice, `xs[i].n = 0`, which zct reads anew each time. Such a fact is now one binder. For a slice written, zct knows the length of the value it was given, as it does for an integer.

User time in seconds, one thread, five runs each, all three fixes included:

| Code | Before | Facts, one binder each | Remembered |
|---|---|---|---|
| zct's own source | 2.80 to 2.86 | 2.77 to 2.85 | 2.70 to 2.77 |
| `std/crypto/aes/soft.zig` | 4.99 to 5.02 | 5.48 to 5.50 | 5.09 to 5.13 |
| `std/zig/parser_generated_oracle.zig` | 0.61 to 0.63 | 0.91 | 0.55 to 0.56 |

`std/crypto/argon2.zig` misses the limit that no file takes 1.5 times as long: 0.04 s before, 0.09 to 0.10 s after. It is the only such file. Chris accepted that on 2026-12-24 if it can be justified, and it can:

- All of it is one function, `indexAlpha`, which multiplies `segments` by three different values, on paths that five `if`s split. Before D1 those products had nothing to do with each other. Now zct sees what they share, so more facts belong to each claim. D1 takes the file from 720 to 1,520 million instructions, and D2 adds 130. An earlier version of this paragraph blamed D2.
- It removes 4 of the file's 56 errors, two of them in that function, and all four were false alarms.
- Over all of Zig's library, products and impossible paths take 4% more instructions and no measurable time: 5.53 to 6.46 s against 5.55 to 5.97 s, five runs each on one core. They remove 88 of 9,468 distinct errors and add none.

## Risks / Trade-offs

- [A mistake in D1 or D2 could accept a wrong program] → A test compares the solver with brute force over small numbers for random facts and products, and each fixed case has a buggy twin that must still fail.
- [A claim with many products takes long] → The rounds and the number of new facts are fixed. No file of Zig's library may take 1.5 times as long as before, except `std/crypto/argon2.zig` (D4).
- [A contradiction in zct's own facts would now hide errors] → Task 2.2 listed every path called impossible on zct's own source and in Zig's library: one, which is right.
- [Slower] → At most 5% more time on zct's own source and 10% on `std/crypto/aes/soft.zig`, which reads much of the library, over five runs each. The first two fixes alone take 2.81 against 2.82 s and 5.30 against 5.02 s.

## Provisional names

The change `fix-false-alarms`; in the code `product`, `multiply`, `monomial`, `products`, `settleProducts`, `multiplied`, `boundsOn`, `worth`, `monomials`, `contradictory`, `consistent`, `placeValue`, `fieldSize`, `size`, the limits `max_monomials`, `max_products` and `product_rounds`, and the test `random_products`.
