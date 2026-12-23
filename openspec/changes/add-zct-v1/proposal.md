# Proposal

## Why

Zig code that Chris or an agent writes can overflow, index out of bounds, leak or write through a dangling pointer, and its tests can still pass. On Zig 0.17.1, a pointer to `items[0]` of a `std.ArrayList(u32)` survived 1000 appends in a passing test, because the allocator grew the buffer in place; the testing allocator caught the write after free only once another allocation forced the buffer to move. A checker that proves rules for every input, written in Zig itself, catches these bugs before they merge, and stops an agent from passing a review by weakening a law.

## What Changes

- New Zig program `zct`, a provisional name, that reads the `assert` calls Zig code already has and `//@` comments written in Zig syntax, translates checked functions into a small dependent core, and proves them, or fails with Zig-style `file:line:col` errors.
- `//@` adds nine words: `check`, `trusted`, `ensures`, `invariant`, `decreases`, `law`, `lemma`, `spec` and `ignore`. Any other `//@` text is ghost code. Leading asserts are preconditions. Adding `//@` lines never changes what Zig builds.
- Safety obligations for integer arithmetic, division, shifts, casts, indexing, slicing, optionals, `unreachable`, asserts, calls and returns, filled by a sound procedure for linear integer arithmetic that never passes when it gives up.
- Laws, lemmas and spec functions, with proofs written as Zig code, and a laws digest that fails the build when a spec is weakened.
- Ownership checks in v1, as Chris chose on 2026-12-21: pointers, allocators, `defer` and `errdefer`, linear resources, unique allocations, and borrows with non-lexical lifetimes. They catch leaks, double free, use after free, pointers that outlive their target, and writes into a buffer its owner moved.
- The borrow rule is configurable, as Chris chose on 2026-12-23: a conflict is an error or a warning for the whole run, and `//@ ignore borrow "<reason>"` hides those of one statement. A reason is always required.
- Diagnostics with counterexample values, a summary that names every trusted assumption, a `zct` command line, and a `zig build check` step for consumer projects.
- A speed gate: `zig build bench` fails when checking its benchmark takes one second or more.
- An interaction-combinator evaluator ported to Zig and compared with the checker's normalizer, which Chris made the condition for accepting the normalizer.

## Capabilities

### New Capabilities

- `annotations`: the `//@` syntax, where blocks attach, ghost code, and which functions are checked.
- `contracts`: preconditions, postconditions, loop invariants and measures, `trusted`, and the safety obligations each Zig operation creates.
- `zig-subset`: which Zig constructs zct translates, the error for any other construct, generics, standard library contracts, and calls between checked and unchecked code.
- `arithmetic`: exact arithmetic in specs, and the guarantees of the procedure that fills obligations.
- `proofs`: laws, lemmas, spec functions, unfolding, proof steps and induction.
- `laws-digest`: the digest of the specs, `zct laws` and `--expect-digest`.
- `ownership`: multiplicities, linear resources, unique allocations, borrows and lifetimes.
- `diagnostics`: error and note format, counterexample values, warnings and the summary line.
- `cli`: the `zct` commands, module resolution, exit codes and build integration.
- `check-speed`: the `zig build bench` budget.
- `evaluator-comparison`: the interaction-net evaluator and the report that compares it with the normalizer.

### Modified Capabilities

None. The project has no specs yet.

Names Claude picked are provisional, the capability names and the `//@` words included; design.md lists them under Provisional names.

## Impact

- New Zig package in this repository: `build.zig`, the `zct` binary, `tests/cases/`, `examples/bugs/`, `bench/`, a sample consumer project, and `docs/comparison.md`.
- No dependencies beyond the Zig standard library. mise pins Zig 0.17.1.
- Ported interaction-net code from projects without a license stays in this private repository, with a comment naming its source.
