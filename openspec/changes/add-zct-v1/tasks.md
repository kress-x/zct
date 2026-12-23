# Tasks

Each task ends with a commit pushed with the kxress identity. Each group ends with `mise run ci` passing, and from group 3 on with `zig build bench` under its one-second budget on klap1-mac.

## 1. M0: Repository

- [x] 1.1 Add `build.zig` and `build.zig.zon` for the package `zct` with a `zct` executable artifact; verify `zig build` writes `zig-out/bin/zct`
- [x] 1.2 Add `zig build test` that runs the unit tests and `zig test` on every Zig file under `tests/` and `examples/`, leaving out `probes/`; verify it passes with one placeholder test and `mise run ci` runs it
- [x] 1.3 Add the `zct check <paths...>` skeleton: recursive `.zig` file collection and exit codes 0, 1 and 2; verify with tests for a directory, a missing path (status 2) and a bad argument (status 2), and that `zig build run -- check probes/zig_like.zig` exits 0

## 2. M1: Core

- [x] 2.1 Add core terms in arenas: sorts `Type` and `Type1`, variables, dependent functions, lambdas, application, `let`, annotation, holes and recursive definitions; verify construction and printing tests in `tests/core/`
- [x] 2.2 Add the normalizer, unfolding total definitions one level on variables; verify normal-form tests and a test that a recursive definition applied to a variable stops after one level
- [x] 2.3 Add bidirectional checking with predicative sorts; verify identity and composition are accepted and a Girard-style term that needs `Type : Type` is rejected
- [x] 2.4 Add the built-in types `Int`, `Bool`, equality with `refl` and rewrite, `Empty` with `absurd`, pairs and subsets, records, sums, `Option`, `Result`, `Slice`, `Array` and `Ptr` with borrow tags; verify one accept and one reject test per type
- [x] 2.5 Add multiplicities 0, 1 and many on bindings; verify a 1-binding used twice or never is rejected, and a 0-binding used only in a type is accepted
- [x] 2.6 Add the arithmetic procedure: Fourier-Motzkin with `<` read as `+ 1 <=`, non-linear atoms, relevance filtering, the constraint limit and the disjunction limit; verify the arithmetic spec scenarios as unit tests, including "gave up" as an error
- [x] 2.7 Add counterexample values by back-substitution, kept only when the facts and negated goal evaluate to true; verify `a + b` overflow on `u32` yields values that overflow, and that values failing evaluation are dropped
- [x] 2.8 Fill holes with the procedure during checking; verify a refinement obligation is accepted when the facts imply it and rejected with facts and counterexample otherwise

## 3. M2: Straight-line Zig

- [x] 3.1 Parse files with `std.zig.Ast` and report parse errors at `file:line:col` with status 1; add the `tests/cases/` runner that compares output with `// expect:` comments; verify a parse-error case passes and a deliberately wrong expectation makes the runner fail
- [x] 3.2 Scan `//@` blocks, parse the leading word and the Zig text, and attach each block to its next token; verify the annotations spec scenarios as cases, including malformed and misplaced words and `@"check"(x)`
- [x] 3.3 Decide which functions are checked and apply the default contract; verify file-wide `//@ check`, one annotated function, and the unannotated `average` overflow case
- [x] 3.4 Map Zig types to the core: integers, 64-bit `usize` and `isize`, `bool`, `comptime_int`, slices, arrays and opaque floats; verify the zig-subset type scenarios as cases
- [x] 3.5 Translate `const`, `var`, assignment, `if`, `switch` on integers, enums and bools, calls and `return`; verify branch-condition facts with the `if (i < xs.len)` case
- [x] 3.6 Create the obligations for arithmetic operators, wrapping operators, division and its builtins, shifts, `@intCast`, indexing, slicing, `unreachable`, asserts and `@memcpy`; verify one passing and one failing case per obligation in the contracts spec, and the Branch condition as a fact scenario with `xs[i]` (3.5 verified that fact with `i + 1`, before indexing existed)
- [x] 3.7 Add contracts: leading asserts and ghost asserts as preconditions, caller obligations, `ensures |r|`, `comptime assert` as a fact, and `trusted`; verify the contracts spec scenarios as cases, and the zig-subset float comparison scenario, which needs `ensures`
- [x] 3.8 Add ghost code: ghost asserts, `const`, `if` and `switch`, with errors for assigning real variables and for real code using ghost names; verify the ghost code scenarios as cases
- [x] 3.9 Add diagnostics: the Zig format, the known-facts note, the counterexample note, fix hints, unsupported-construct errors that name the way around, trust notes and the summary line; verify the diagnostics spec scenarios as cases with exact expected output (the weakened-facts scenario and the loop-invariant hint move to 4.1, the unwrap hint to 4.3, and the summary fields and trust notes to the tasks that supply them; see design D5)
- [x] 3.10 Add `examples/bugs/` pairs for overflow in an average, division by a value that can be zero, and slicing past the end; verify each buggy file fails at its seeded line, each twin passes, and both compile with `zig test`
- [x] 3.11 Add the benchmark generator and `zig build bench` with ReleaseFast, per-phase timing and the one-second budget, with a `-Dbudget-ms` option for testing; verify it passes on klap1-mac and fails with `-Dbudget-ms=1`
- [x] 3.12 Add the sample consumer project in `examples/consumer/` depending on zct by path, with `zig build check` and an install step that depends on it; verify `zig build check` and `zig build` fail with a seeded bug and pass without it
- [x] 3.13 Write the README: the syntax, `zct check`, the consumer setup and the soundness gaps known so far; verify its example is a `tests/cases/` file that passes

## 4. M3: Loops, data, pointers and allocators

- [x] 4.1 Translate `while` and `for` with `invariant |n|`, `decreases`, `break` and `continue` as local recursive functions; verify the `sum` invariant case, a broken invariant, a non-decreasing measure and the off-by-one `while (i <= xs.len)` case, and the diagnostics spec's weakened-facts scenario and loop-invariant hint (from 3.9) (the `x == xs[i]` fact of a `for` capture moves to 4.5, and `decreases` on a recursive function to 4.2; see design D5)
- [x] 4.2 Decide totality from measures and `for` loops; verify a total and a partial function are classified as the proofs spec says, with `decreases` on recursive functions checked and a `rec` without a measure no longer unfolding (from 4.1)
- [x] 4.3 Translate optionals (`.?`, `if (opt) |v|`, `orelse`) and error unions (`try`, `catch`, `ensures` on the success value); verify the unchecked-unwrap case and an `E!T` postcondition case, with the unwrap hint (from 3.9) (the unwrap is verified on a `?usize` parameter, and the contracts spec's `indexOfScalar` scenario moves to 4.7; `try`, and a `catch` or `orelse` that leaves, only at the top of a statement; see design D5)
- [x] 4.4 Translate structs, enums and tagged unions, with `switch` on unions; verify field access and payload capture cases (assigning a union's field, method calls, `==` between two unions, fields in contracts, `@intFromEnum`, and captures on `else`, of the tag or by pointer stay unsupported; see design D5)
- [x] 4.5 Translate `*T` and `*const T` reads and writes, and slice writes that forget non-unique contents and keep lengths; verify the aliased-write and length-survives scenarios, and the fact `x == xs[i]` inside `for (xs, 0..) |x, i|` (from 4.1) (every write counts as non-unique until uniqueness in 5.10, and forgets every type it may reach; `&` works only on a local, as a direct argument of a call outside the arms of a join; pointer captures, `[*]T`, indexing or coercing a `*[n]T`, pointer `==`, field writes through a pointer field, types that reach themselves through a pointer and global `var`s stay unsupported, and a dereference in a leading assert makes no precondition; see design D5)
- [x] 4.6 Check generics once per concrete type, with the instantiation note, and list uncalled generics as unchecked; verify the `max(u8, ...)` and `max(i32, ...)` cases (narrowed, see design D5's notes on generic functions: a `comptime` value or `noalias` parameter, `&x` for an `anytype` parameter and `@TypeOf` of a local are unsupported; zct stops at 32 instances of one function; the note names only the call that made the instance; the trust note for unchecked generics moved here from 4.8)
- [x] 4.7 Add the standard library contract table from design D5, allocator and container entries included, and the unsupported-call error for anything else; verify the `indexOfScalar` and `std.sort.pdq` cases, and the contracts spec's unchecked-unwrap scenario on `indexOfScalar` (from 4.3) (narrowed, see design D5's notes on the standard library and on allocators and containers: a method that takes its receiver by pointer forgets the receiver, `.empty` gives no facts, a receiver must be a local or a parameter and not a pointer for a method that takes a value, a call that takes its receiver by pointer is unsupported inside an expression that branches, `ArrayList` literals and std values such as `std.heap.page_allocator` are unsupported, `x orelse 0` gets no payload facts, and a std import inside a container is not recognized)
- [x] 4.8 Treat calls to unchecked functions as any value of their type, count them, and reject calls whose return type needs comptime evaluation; verify the unchecked-callee case and its summary note, with trust notes for unchecked callees (unchecked generics moved to 4.6) and the summary's unchecked-calls count (from 3.9) (narrowed, see design D5's notes on calls to unchecked functions: an alias whose value needs comptime evaluation gets the plain return-type error)
- [x] 4.9 Resolve names across files through relative `@import` and `--module`, with unresolved modules giving unchecked calls; verify the cli spec module scenarios (narrowed, see design D5's notes on imports and modules: a call through an unresolved import needs its result's type from its place, so as an operand, under `try` or as the value of a `const` without a type it is unsupported; a struct, enum or union type and a generic function of another file are unsupported; a constant in another file's contract must have a literal value; an `@import` counts only as a `const` at the top of a file)
- [x] 4.10 Scan unchecked code for calls to checked functions with preconditions and warn, exempting `test` blocks; verify the unchecked-caller and test-caller cases and exit status 0 on warnings only, and the summary's count of calls from unchecked code (from 3.9) (narrowed, see design D5's notes on calls from unchecked code: zct does not follow an alias of a function or a type, a path of more than two names such as `mod.Type.f(...)`, or a struct declared in a function's body)
- [x] 4.11 Copy `defer` onto every exit path and `errdefer` onto error paths, in reverse order; verify translation tests for order and for error-only paths (narrowed, see design D5's notes on defer and errdefer: a `defer` or `errdefer` in ghost code is unsupported)
- [x] 4.12 Add `examples/bugs/` pairs for an off-by-one loop, an unchecked `.?` and a sum that overflows without its invariant; verify each fails at its seeded line and each twin passes
- [x] 4.13 Extend the benchmark templates to loops, data, pointers and allocators, and the README with the new gaps; verify `zig build bench` is still under budget

## Real-code support (chosen by Chris on 2026-12-22, before M4)

zct's own `src/`, with `//@ check` on top of each file, is the measure: at 4a1fd68, each of its 476 functions had an error, 471 of the 481 errors being unsupported constructs. Each task below reports how many functions zct reads to the end and how many have no error.

- [x] 4.14 Give each struct, enum and union a type of its own in the core, read only when code looks inside it, so that containers of other files, dotted names such as `core.Value`, `@This()`, files used as structs and containers that contain themselves work, and make a type zct cannot read opaque instead of an error; verify cases for each, and that memory reached through an opaque type is forgotten (20 of 498 functions have no error, from 0 of 476)
- [x] 4.15 Translate method calls on the containers of the checked files, `x.f(...)`, `T.f(...)` and `a.b.f(...)`, with Zig's rules for the receiver; verify a contract used through a method and a method that writes through its receiver (70 of 515 functions have no error, some of them with calls among the 178 unchecked ones; a call of a function zct has no declaration or contract for became an unchecked call here, not in 4.17)
- [x] 4.16 Support integers of up to 128 bits; verify overflow and range cases for `i128`, `u128` and `u65` (still 70 of 515: the few functions with wide integers have other errors)
- [x] 4.17 Read the standard library's own source for the types and signatures the table lacks, or record why not; verify a call of a function outside the table counts as an unchecked call (87 of 530 functions have no error, with 322 unchecked calls; the run takes 0.29 s, up from 0.13 s)
- [x] 4.18 Translate the constructs that stop the most functions of `src/`, by the count measured after 4.17, listing each here as it lands
  - `try` and other code that leaves a statement anywhere inside it, labeled blocks, loops that yield a value, `while` captures, `else |err|`, and `@as`; 127 of 547 functions have no error
  - tests and captures of opaque values and errors, `switch` captures of any kind but by pointer, `inline` prongs, `x catch null`, `x orelse error.E`, and tests that hold for fields, pointer targets, enums and bools; 156 of 571 functions have no error
  - string and array literals, `undefined`, arrays as slices, writes to array items and `for (xs) |*x|`; 223 of 586 functions have no error
  - constants and variables of a file or type, `comptime` parameters, and paths that merge past 200 statements; 266 of 609 functions have no error
  - operations on opaque values as counted assumptions, preconditions zct cannot state, destructuring, saturating and bitwise operators, writes through pointer fields and captures, types declared in a body, labeled `switch`, and more built-ins; 362 of 645 functions have no error, with 1456 unchecked calls and 378 unchecked operations; 17 errors left are about constructs, no kind more than 3 times, so this task ends here
- [x] 4.19 Triage what zct reports in its own `src/`: fix each real bug, and record the rest; update the README and rerun `zig build bench` under budget (392 of 695 functions have no error, with 1537 unchecked calls and 391 unchecked operations, in 2.1 s; one real bug found, in `src/main.zig`; the 303 left lack a precondition, an `ensures` or an invariant, and 18 of their errors are unsupported constructs)

## 5. M4: Laws, proofs and ownership

- [x] 5.1 Add laws: allowed statements, hypotheses and claims; verify the law scenarios, including the error for a real statement in a law, and the summary's laws-proven count (from 3.9)
- [x] 5.2 Unfold total callees one level in laws, lemmas and specs, and keep partial ones opaque; verify `getFirst` needs no proof and the partial-callee case fails
- [x] 5.3 Add proof steps: ghost asserts, ghost calls to laws, and ghost `if` and `switch` case splits; verify the using-another-law and case-split scenarios
- [x] 5.4 Add induction through recursive ghost calls under `decreases`; verify `countTwo` is proven and a non-decreasing recursive ghost call fails
- [x] 5.5 Add lemmas and spec functions, with totality and side-effect checks; verify the spec-function scenarios and that lemmas are checked
- [x] 5.6 Make every law in `tests/` and `examples/` called from a `test` block; verify `zig build test` runs them
- [x] 5.7 Add the laws digest per design D9, `zct laws` and `--expect-digest`, and pass `--expect-digest laws.digest` in `examples/consumer`; verify every laws-digest spec scenario, including `zig fmt` and path-order stability, the digest in the summary line (from 3.9), and the cli spec's consumer scenario with the digest (from 3.12)
- [x] 5.8 Add the use-counting pass: resources from the table and the `deinit` convention, moves, and `defer` and `errdefer` paths; verify the leak, error-path leak, container, user type, double free, use after free and copy-then-deinit scenarios (narrowed, see design D8's notes: conditions of different `if`s are not compared, a resource stored where zct has no name for it is lent and never a leak, and a field behind a pointer that is overwritten while it owns something is not reported)
- [x] 5.9 Infer parameter ownership and returned ownership, solving recursive functions together, and count unchecked and `trusted` callees as ownership gaps; verify the callee-frees and returned-allocation scenarios and the summary count, with a trust note per ownership gap and the full "Summary of a run" scenario (from 3.9) (narrowed: a callee without a declaration also silences the leak report for its arguments)
- [x] 5.10 Keep facts about other memory across writes through unique allocations; verify the fresh-buffer scenario (narrowed: only for a `const` that `alloc`, `create` or `dupe` made, up to the first statement that may alias it, with a loop or a `defer` as one statement, and off in a file that names `FixedBufferAllocator`)
- [x] 5.11 Add the borrow dataflow pass: loans, shared and mutable borrows, liveness for non-lexical lifetimes, and conflicts with mutating, growing, moving and freeing the owner; verify the two-mutable, shared, list-grows and by-value scenarios, the list-grows case built from `probes/dangling.zig` (narrowed: an unchecked callee is taken to change only what its mutable arguments point at, and a borrow kept in a container conflicts only with what frees its target)
- [x] 5.12 Reject borrows that outlive a local, and check returned borrows with `borrows(r, p)`; verify the pointer-to-local, ambiguous-source and caller-keeps-source scenarios
- [x] 5.13 Treat arena allocations as regions; verify the arena-without-free and use-after-arena-deinit scenarios (an allocator whose name contains `arena` counts as one, which is a guess)
- [x] 5.14 Decide owned and borrowed fields per design D8, each with its own loans, so that one struct may borrow from several owners; verify the tokenizer and owned-buffer scenarios
- [x] 5.15 Reject parent pointers, cyclic structures, `@ptrCast` and `[*]T` outside `trusted`; verify the parent-pointer case and that the same code passes inside a `trusted` function (narrowed: an index into a `[*]T` and its address are rejected, passing one on is not)
- [x] 5.16 Add `examples/bugs/` pairs for a broken law, a leak, a double free, a use after free, a pointer to a local returned, and the moved `ArrayList` buffer; verify each fails at its seeded line and each twin passes
- [x] 5.17 Extend the benchmark templates to laws and ownership with timing for both ownership passes, and the README with the laws workflow and ownership limits; verify `zig build bench` is still under budget and names the ownership phases

## 6. M5: Interaction-net comparison

- [x] 6.1 Port an interaction-combinator evaluator into `src/inet/` from abstract-algorithm, the Interaction Calculus or HVM4, with a header naming the source and commit; verify reduction tests on Church-numeral arithmetic
  - Done with abstract-algorithm, the least code of the three (D12).
- [x] 6.2 Translate core terms to nets and read results back, encoding built-in types as λ-terms; verify round trips match the normalizer on the M1 core tests
  - Every term that the helpers in `tests/core/` normalize or type-check goes through both evaluators.
- [x] 6.3 Record every core term the normalizer sees while running `tests/` and `bench/`; verify the recorded count equals the normalizer's call count
  - Recorded are the files in `tests/` except `tests/inet/`, whose terms test the other evaluator, the cases in `examples/bugs/`, and the benchmark. Unit tests inside `src/` are left out. The recordings held as many calls as the normalizer counted, 1,206,134 in the first run, and a separate counter from before the recorder existed gave the same numbers for the cases and the generated file.
- [x] 6.4 Add the comparison runner with a per-term time limit, recording matches, differences, failures, timeouts and times; verify on a term that copies a copy of itself that the run records the failure or timeout and continues
  - The report counts 406 terms whose normal form neither evaluator finishes in 100 ms, all from tests of functions with many paths. The checker never asks for these normal forms.
- [x] 6.5 Generate `docs/comparison.md` with the differences, total times, ten slowest terms per evaluator and the conclusion; verify regenerating it from the same run gives the same file
- [x] 6.6 Apply the switching rule from the evaluator-comparison spec, keeping the normalizer unless the report shows a clean gain; verify `zig build test` and `zig build bench` pass with whichever evaluator the checker uses
  - The normalizer stays: the net is slower on the benchmark.

## 7. v1 integration checks

- [x] 7.1 Run zct on every file in `examples/bugs/`; verify each buggy file fails at its seeded line and each fixed twin passes
- [x] 7.2 Verify the consumer project fails `zig build check` and plain `zig build` on a seeded bug and passes both without it
- [x] 7.3 Verify `zig build bench` takes under one second on klap1-mac with every phase timed
  - 0.04s on 2026-12-23, with a line for each phase.
- [x] 7.4 Verify `zig build test` passes on klap1-mac and klap0-devuan
  - klap0-devuan found two problems, both fixed: a debug build for x86-64 stops at `@rem` and `@mod` of the minimum by -1, which the contracts spec had taken for 0, and the case that declares C functions needs libc on Linux.
- [x] 7.5 Verify the README lists every soundness gap the zig-subset spec names, and `docs/comparison.md` comes from a run on the final tests and bench
- [x] 7.6 Verify `mise run ci` passes, `openspec validate --all --strict` included

## 8. Settings of the borrow rule

- [x] 8.1 Read `//@ ignore borrow "<reason>"` in `src/annotations.zig`; verify with cases for a missing, empty and blank reason, an unknown rule, and a comment in the wrong place
- [x] 8.2 Hide the borrow conflicts of the statement a comment covers, name each used comment in a note, count them in the summary line, and warn about unused ones; verify with cases for the next statement, the body of a loop, a free, a `defer` and a generic function
- [x] 8.3 Add `--borrows error|warning`; verify with command-line tests for both levels, the default and a bad level, and their exit statuses
- [x] 8.4 Cover the comments in the laws digest and in `zct laws`; verify that adding one, changing its reason and changing its statement each change the digest, and that `zig fmt` does not
- [x] 8.5 Describe the comment and the option in the README, with an example in `examples/`; verify that the example compiles and checks as the README says
- [x] 8.6 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 9. Fixes found after v1

- [x] 9.1 Treat calls of two different functions on the same arguments as two values, and compare the arguments of two calls from the first on; verify with cases for a number, a slice of the same element type and one of another, each accepted before, and that no message names a slice as a number
  - Found while testing `reuse-checker-memory`. `zct` accepted `if (low(n) > 5) return; assert(high(n) <= 5);`, which panics.

## Workflow follow-up

- Settle the provisional names in design.md with Chris before archive, since archive turns capability names into directories.
- Archive the change once Chris has reviewed v1, and verify the main specs under `openspec/specs/`.
