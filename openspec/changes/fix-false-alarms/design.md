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

This is not part of `prove`, since its tests and the spec say that unrelated facts play no role there.

### D4. A field write keeps the slice lengths beside it

`memoryWrite` already states that the integer fields beside the one written keep their values. It now says the same of the lengths of slice fields. The fields of one struct do not overlap, so this is as sound as it is for integers. What the slices point at follows the existing rules.

The prototype adds these facts at every field write, and that is too slow: a file of Zig's library went from 5.30 to 5.81 s, and `std/zig/parser_generated_oracle.zig` from 0.64 to 1.12 s. The real version must do less. ⚠️ Two ways, neither tried: one fact for each slice instead of the seven or so binders that unpacking it makes, and adding the fact only when a later read of the field needs it. If neither meets the limits below, this fix is left out and the other two ship.

## Risks / Trade-offs

- [A mistake in D1 or D2 could accept a wrong program] → A test compares the solver with brute force over small numbers for random facts and products, and each fixed case has a buggy twin that must still fail.
- [A claim with many products takes long] → The rounds and the number of new facts are fixed. No file of Zig's library may take 1.5 times as long as before.
- [A contradiction in zct's own facts would now hide errors] → Task 2.2 lists every path called impossible on zct's own source and in Zig's library, and a sample is read by hand.
- [Slower] → At most 5% more time on zct's own source and 10% on `std/crypto/aes/soft.zig`, which reads much of the library, over five runs each. The first two fixes alone take 2.81 against 2.82 s and 5.30 against 5.02 s.

## Provisional names

The change `fix-false-alarms`; in the code `product`, `multiply`, `monomial`, `products`, `settleProducts`, `multiplied`, `boundsOn`, `worth`, `monomials`, `contradictory`, `consistent`, `placeValue`, `fieldSize`, `size`, the limits `max_monomials`, `max_products` and `product_rounds`, and the test `random_products`.
