# Design

"Claude's call" marks a choice Claude made without Chris; ⚠️ marks a claim not yet checked. Most names here are provisional: see Provisional names at the end.

## Context

See proposal.md for why. The specs in this change state what zct does; this file says how.

The design follows Bend 2's `LAWS.bend` and `PROOF.bend` workflow: a human writes the laws, an agent changes code, and `zig build check` refuses a change that breaks a law. Victor Taelin's projects shape it as inspiration:

- Kind and Formality-Core: a small dependent core, equality checked by normalizing, proofs that are ordinary programs. Here the core stays inside the checker and proofs are Zig code.
- Bend 2: laws plus proofs as the agent workflow, and an explicit escape hatch (`@unsafe` there, `//@ trusted` here). Its README says its values are affine, which the ownership checks follow.
- abstract-algorithm, optlam, the Interaction Calculus, ICC and HVM4: not used by the checker in v1. M5 ports one to Zig and compares it with the normalizer.

Constraints checked on 2026-12-21 with Zig 0.17.1:

- `std.zig.Ast.parse(gpa, source, .{})` takes `ParseOptions`; `std.meta.fields` is gone; function type info lists `param_types` but no names and no body. mise pins 0.17.1 so the parser code does not break on upgrades.
- Plain `//` comments are not tokens. zct finds `//@` lines by scanning the source text and attaches each block to the first token after it, by byte offset.
- `///` doc comments are rejected inside function bodies ("expected statement, found 'a document comment'"); `//@` is allowed anywhere, and `zig fmt` leaves it in place.
- An unused capture is a compile error, so a capture cannot exist only for a spec. That is why `invariant |n|` captures on the annotation.
- `std.ArrayList(T)` is unmanaged in 0.17.1: `.empty`, `append(gpa, x)`, `deinit(gpa)`. A pointer to `items[0]` survived 1000 appends in a passing test when the allocator grew the buffer in place; the testing allocator reported the write after free only once another allocation forced a move. The probe is in `probes/dangling.zig`.

The syntax is approved by Chris ("it's neat, the syntax looks perfect"):

```zig
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn get(xs: []const u8, i: usize) u8 {
    assert(i < xs.len);
    return xs[i];
}

// zct reports: cannot prove a + b <= 4294967295 (u32 overflow).
fn average(a: u32, b: u32) u32 {
    return (a + b) / 2;
}

//@ ensures |r| r <= xs.len * 255
fn sum(xs: []const u8) u32 {
    assert(xs.len <= std.math.maxInt(u32) / 255);
    var total: u32 = 0;
    //@ invariant |n| total <= n * 255
    for (xs) |x| {
        total += x;
    }
    return total;
}

//@ law
fn getFirst(xs: []const u8) void {
    assert(xs.len > 0);
    assert(get(xs, 0) == xs[0]);
}
```

## Goals / Non-Goals

**Goals:**

- The core and its checker stay near 1000 lines, sized like Formality-Core, excluding the Zig translation and the ownership passes.
- Every assumption made on trust is visible in the output; nothing unsupported passes silently.
- Checking the benchmark stays under one second on klap1-mac.

**Non-Goals:**

- Many-item pointers `[*]T`, `anyopaque`, async, threads, inline assembly, `packed` and `extern` types, and comptime metaprogramming such as `inline for` and `@typeInfo`. Pointers `*T` and `*const T`, allocators, `defer` and `errdefer` are in v1, as Chris chose on 2026-12-21 ("Ownership checks in v1").
- An SMT solver or a tactic language. Automation is one procedure for linear integer arithmetic; everything else is a proof step written in Zig.
- Interaction nets or optimal evaluation inside the checker, apart from the M5 comparison, and compiling the core to anything.
- An editor plugin or language server.
- Rust's whole borrow checker. The ownership rules are a Rust-like discipline for the Zig zct checks, with `trusted` as the escape hatch.

## Decisions

### D1. `//@` comments read by a native Zig program

Chris left the approach to Claude ("you decide"). zct parses Zig with `std.zig.Ast`, reads `//@` blocks, translates checked functions into a core and checks them. `zig build check` runs it.

Alternatives:

- Specs at comptime, checked inside the Zig compiler. Rejected: `@typeInfo` of a function has no body and no parameter names, so the checker would read its own file back with `@embedFile` and run entirely in the comptime interpreter, with its branch quota and no debugger. Zig cannot quote code, so a claim would be a string anyway.
- Specs as comptime builder calls such as `spec.lt(.i, spec.len(.xs))`. Rejected: verbose, and it still needs source reading to see bodies.

Trade-off: a typo in an annotation is caught only by zct, not by the Zig compiler.

### D2. Syntax choices inside Chris's rule

- Leading asserts are the precondition. Claude's call: TigerStyle and the standard library already use asserts this way, so most functions need no annotation, and the runtime assert still guards calls zct cannot see.
- `ensures |r|` and `invariant |n|` capture on the annotation, as Zig captures values (Claude's call, forced by the unused-capture error).
- Laws read arithmetic as exact (Claude's call). Running a law as a test uses Zig arithmetic, which differs only when a value leaves its type's range, and then the test panics rather than passes.
- A user type is a resource when it declares a `deinit` method. Claude's call, replacing the `//@ resource` word the earlier draft proposed: Zig code already follows this convention, std containers included, so ownership needs no ninth word and no annotation on existing types.

### D3. Pipeline

1. Parse each file with `std.zig.Ast` and scan the source for `//@` blocks.
2. Parse each block: its leading word, then the Zig text after it with `std.zig.Ast`. Attach it to its token.
3. Resolve names across the files given, following relative `@import`s and `--module name=path`.
4. Translate checked functions, laws, lemmas and spec functions into core terms.
5. Type-check them, filling holes with the arithmetic procedure.
6. Run the ownership passes on checked functions: use counting, then borrow dataflow.
7. Print diagnostics, the trust notes and the summary.

Blocks (Claude's calls, made in task 3.2; the wording of every annotation error is Claude's too):

- A word and its text fill one line; only ghost code spans lines, as consecutive `//@` lines with nothing but indentation before them.
- The text after a word is parsed as one expression, and ghost code as the statements of a block, both in ZON mode from a copy of the file from the block's first `//@` to the end of its last line with everything else blanked, so the parser's errors land at the file's line and column.
- A `//@` after code on the same line is an error ("annotation must be on its own line"), because it would sit after the token it seems to annotate.
- `//@ check` at the top of a file may follow `//!` doc comments, which Zig requires before any declaration.
- Ghost code may also sit just before a block's closing brace.
- A misplaced block is reported and dropped. A malformed block is reported and kept, marked malformed, so later phases skip what depends on it; a block that is both reports only its parse error.

zct never runs the code it checks. Every variable stays a symbol, so one proof covers every input. Data lives in index-based arrays and arenas, one arena per file and one per function check, freed when the check ends.

### D4. The core

- Sorts `Type : Type1`, and `Type1` has no type. A function type lives in the larger sort of its domain and codomain. Claude's call: Kind's `Type : Type` makes every law provable through Girard's paradox, and two predicative sorts cost almost nothing.
- Terms: sorts, variables, dependent functions `(x: A) -> B`, lambdas, application, `let`, annotation, holes, and recursive definitions with a decreasing argument.
- Built-in types: `Int`, `Bool`, equality with `refl` and a rewrite eliminator, `Empty` with `absurd`, dependent pairs and subsets `{x: A | P}`, records and sums, `Option(T)`, `Result(E, T)`, `Slice(T)` with `len` and checked access, `Array(n, T)`, and `Ptr(T)` with uniqueness and borrow tags used only by the ownership passes.
- Comparisons on `Int` are types; their proofs come from the arithmetic procedure, facts in scope, or proof steps.
- Every binding carries a multiplicity, 0, 1 or many, as in Quantitative Type Theory (the core of Idris 2). Specs and ghost code bind at 0, so naming a resource in a spec does not use it up. Resources bind at 1. Task 3.8 binds ghost values at many for now; see D5.
- Equality of types is checked by normalizing both sides. Checking is bidirectional. No implicit arguments: a generic law takes `comptime T: type` explicitly, as Zig does.
- Proof steps map onto terms: a ghost call to a law is application, `if` and `switch` are `match`, recursion with `decreases` is induction, each `assert` is a hole.
- A function `fn f(a: A, b: B) R` with precondition `P` and postcondition `Q` has type `(a: A) -> (b: B) -> P -> {r: R | Q}`.

| Zig | Core |
|-----|------|
| `u8` to `u64`, `i8` to `i64` | `{x: Int \| lo <= x <= hi}` |
| `usize`, `isize` | same, as 64-bit |
| `comptime_int` | `Int` |
| `bool` | `Bool` |
| `[]const T`, `[]T` | `Slice(T)`, with a shared or mutable borrow tag |
| `[N]T` | `Array(N, T)` |
| `*const T`, `*T` | `Ptr(T)`, with a shared or mutable borrow tag |
| `?T` | `Option(T)` |
| `E!T` | `Result(E, T)` |
| `struct`, `enum`, `union(enum)` | record, sum, sum with payloads |
| `std.mem.Allocator` | opaque, tagged general or arena by where it came from |
| `comptime T: type`, `anytype` | checked once per concrete type |
| `f32`, `f64` | opaque; operations uninterpreted |
| `[*]T`, `anyopaque`, `packed`, `extern` | unsupported |

### D5. Translating Zig

- `const` and `var` become `let`; assignments become new `let` versions (single static assignment).
- `if` and `switch` become `match`; each branch gets its condition as a fact.
- A loop becomes a local recursive function over the variables it modifies, found syntactically. The invariant is that function's precondition. Without one, modified variables keep only their type ranges at the loop head.
- `defer` and `errdefer` are copied onto each exit path of their scope, `errdefer` only onto error paths, in reverse order, before translation.
- A function is total when its loops have measures or are `for` loops over a range or slice, and its recursion has a measure. Partial functions are checked but never unfold.
- Writes through a slice or pointer: the bounds obligation, then zct forgets the contents of every non-unique slice or pointee with that element type, keeping lengths. Writes through a unique allocation keep every other fact. Task 4.5 forgets the memory of every type that overlaps the one written, as its calls below say; keeping facts across a write through a unique allocation waits for task 5.10.
- A call to an unchecked function returns any value of its Zig type. When the return type needs comptime evaluation, the call is unsupported.
- Standard library table (Claude's call): `std.math.maxInt`, `std.math.minInt`, `std.debug.assert`, `std.mem.eql`, `std.mem.indexOfScalar`, `@min`, `@max`, `@memcpy`, allocator `alloc`, `free`, `create`, `destroy`, `dupe`, `ArenaAllocator.init`, `.allocator()` and `.deinit`, and `ArrayList` `.empty`, `append`, `items` and `deinit`. It grows as the examples need it; any other std call is unsupported, and a `trusted` wrapper is the way around. Since task 4.7 it is the file `src/std_table.zig`, and `std.debug.assert`, `@min`, `@max` and `@memcpy` are translated where statements and expressions are instead (see the notes on the standard library below).
- Generics are checked once per concrete type a checked caller passes (Claude's call). Checking once for every `T` would reject `a + b` on `T`, which rules out the numeric generics agents write.
- Calls from unchecked code (Claude's call): zct scans every function in the given files for `f(...)`, `mod.f(...)` and `Type.f(...)` and warns on calls to checked functions with a precondition. Method calls `x.f()` in unchecked code need type inference and are not seen.

Which functions are checked, and how a body becomes a term (Claude's calls, made in task 3.3):

- `trusted` wins: a function annotated `trusted` is not checked, whatever else annotates it and even in a file that starts with `//@ check`, since the annotations spec's trusted wrapper carries `ensures` too. A function with a malformed block before it or in its body is not checked either: its parse error is already reported, and what depends on the block cannot be checked. Functions inside a `const S = struct { ... }` are checked like top-level ones; `test` blocks are not.
- Until the tasks that handle them, `law`, `lemma` and `spec` are unsupported-construct errors, and their bodies are not checked as code. Task 3.7 handles `ensures`, and task 4.2 `decreases` on a function, which was an unsupported-construct error until then.
- The first construct zct cannot translate ends that function's translation, with one error at it, so one gap does not bury the file in follow-on errors.
- The encoding, within D4's open "exact core term encoding": a function is a lambda per parameter, annotated with its type. An integer parameter is an `Int`, followed by two erased parameters whose types are its range's bounds, `le(lo, x)` and `le(x, hi)`, rather than a `{x: Int | ...}` subset, because the arithmetic procedure reads comparisons in scope and not subsets. Each computed value is a `let`, and each operation that can fail adds an erased `let` of a hole whose type is the claim that it does not fail.
- `x / d` on unsigned integers is the built-in `div(x, d, p, q)`, whose holes `p` and `q` claim `0 <= x` and `0 < d`, and whose type is a subset giving the quotient's bounds, `0 <= r <= x` and `r * d <= x < r * d + d`; the translation binds its proof at 0 so the procedure sees the bounds. The non-negative dividend always holds for unsigned operands today; it is there for when operands carry their own facts. Signed `/` waits for its minimum-by-minus-one obligation.
- `+` on an unsigned type claims only the upper bound, since the lower one follows from its operands' ranges; on a signed type it claims both, as two errors.
- Peer types follow Zig: a literal takes the other operand's type, and of two integer types the one whose range holds the other's wins. Any other pair is unsupported, as Zig rejects it.
- The checker records every hole it cannot fill instead of stopping at the first, and takes each as proven afterwards, so one function reports every failing operation. Messages are then sorted by where they point, each note staying after its error.
- When the procedure stops at its limits, the error says so: `cannot prove ... (u64 overflow): the arithmetic procedure gave up`. A translation that does not type-check is a zct bug and is reported as `internal error: the translation does not check: <error>` at the function.

How Zig types map to the core (Claude's calls, made in task 3.4):

- An integer type is an `Int` with its range as two erased facts; `usize` and `isize` have 64 bits, and `comptime_int` is an `Int` with no range. `bool` is `Bool`.
- `[]T` and `[]const T` are `Slice(T)` and `SliceConst(T)`, followed by two erased facts on the length, `0 <= len(T, xs)` and `len(T, xs) <= maxInt(usize)`; `xs.len` is that `len`, typed `usize`. Only plain slices: sentinel, aligned, `allowzero` and `volatile` slices are unsupported, and so was `*T` until task 4.5. `[*]T` stays unsupported.
- `[n]T` with a literal `n` is `Array(n, T)`, and `a.len` is the integer `n` typed `usize`, as Zig knows it at compile time. A length that is not a literal is unsupported.
- `f32` and `f64` are `Float(bits)`, whose `+` and `/` are the built-ins `fadd` and `fdiv`: no rule reduces them and they carry no obligation, since Zig's default float mode defines overflow and division by zero. The checker knows only that equal arguments give equal results. Float literals, floats mixed with integer literals, `f32` to `f64` widening, and `f16`, `f80` and `f128` are unsupported for now, though Zig accepts them.
- Coercion follows Zig where it is simple: an integer type to one whose range holds it, a comptime-known integer to any type whose range holds its value, `[]T` to `[]const T`, and otherwise only to the same type. Element types must be the same, so `[][]u8` to `[]const []const u8`, which Zig allows, is unsupported.

How statements and calls map to the core (Claude's calls, made in task 3.5):

- The body is translated in continuation-passing style: each statement gets the statements after it, so a branch translates the rest of the function once on each of its paths, under that path's facts. Code after an `if` that falls through is therefore checked once per path, which grows exponentially with a run of such `if`s; an error found on several paths is reported once. Joining the paths instead would need the facts that hold on every path, which the arithmetic procedure cannot compute.
- A comparison of integers is a `match` on one of three new built-ins, `decideLt`, `decideLe` and `decideEq` (provisional names), whose result is a `Bool`-shaped sum with a proof in each variant: `lt(x, y)` or `le(y, x)`, `le(x, y)` or `lt(y, x)`, and `Eq(Int, x, y)` or its negation. `>` and `>=` swap the operands and `!=` swaps the prongs. Two literals are compared at translation time. `and`, `or` and `!` are nested matches, so a condition's facts reach its prong, and the negations of all of an `or`'s conditions reach the `else`.
- A comparison used as a value, such as `return a < b`, is a `Bool` built from those matches. Its facts stay inside them, so a later `if (ok)` on that value learns nothing from it.
- `==` and `!=` on bools or on values of one enum compare variants with nested matches, giving a `Bool`.
- A `var` is a name for its latest value: an assignment, `+=` or `/=` binds the new value and the name points to it. Each prong keeps its own assignments.
- An `if` or `switch` that yields a value joins its prongs in `Subset(T, P)`, where `P` is the range of the value's type (the range of the length for a slice), so the range survives the join: each prong proves its value is in range with a hole, and the joined value is unpacked with `value` and `proof`. The type of the value is the declared one, or else Zig's peer type of the prongs, found by translating each prong once and dropping the result. A joined `comptime_int` is unsupported, as Zig rejects one that depends on a condition known only at run time.
- A `switch` on an enum is a `match` on its variants, with the `else` prong for those it does not name. A `switch` on a bool is a `match` on `Bool`. A `switch` on an integer tests its prongs in order: each item is `decideEq` with the scrutinee, a range is two `decideLe`, and the `else` prong is what is left. Without an `else`, the last prong is what is left and loses its own fact. Captures, which task 4.4 allows on a tagged union, `inline` prongs and labeled switches are unsupported.
- An enum is a sum of unit variants, found by name in the function's container or at the top of the file. Non-exhaustive enums are unsupported. Enums go only as far as `switch`, `==` and, since task 4.4, the fields of structs and unions need: `@intFromEnum` is unsupported.
- A call to a function of the file is an application of a lambda bound at the top of the term, whose type is the callee's signature, with the return type a `Subset` by its range. Task 3.7 adds the callee's contract to that type. A function whose signature zct cannot translate is not bound, and a call to it is unsupported. Name lookup is written by hand over the syntax tree; the standard library's AstGen and ZIR resolve names too and could replace it later.
- A `void` function may fall off its end, which returns `.{}`. Any other function must end each path in `return`, or `unreachable` once task 3.6 handles it.
- New unsupported constructs (provisional wording): indexing and slicing until 3.6, labeled blocks, `undefined`, `comptime` declarations, assignment to a `const` or a parameter, and a `var` of type `comptime_int`.

How operations that can fail map to the core (Claude's calls, made in task 3.6):

- `+`, `-`, `*` and compound assignments on an integer type claim that the result fits it: both bounds on a signed type, and on an unsigned one only the bound the operands' ranges do not give, the upper for `+` and `*` and the lower for `-`. Unary `-` claims the upper bound, and on an unsigned type it is unsupported, as Zig rejects it. A `comptime_int` result claims nothing, since Zig computes it at compile time.
- `+%`, `-%` and `*%` are exact modular arithmetic, `x - k * m` with `k = floorDiv(x, m)` and `m` the size of the type's range, and claim nothing. `@truncate` is the same into its result type. `@intCast` claims that its operand fits its result type. Both take the result type from a declaration, a return or a parameter; the right side of a compound assignment gives none, so there they are unsupported.
- `/` and `%` on unsigned integers are `div` as in task 3.3, and `%` is `x - div(x, d) * d`. On signed integers they stay unsupported, since Zig rejects them on values known only at run time. `@divTrunc`, `@divFloor`, `@rem` and `@mod` on unsigned integers are the same `div`. On signed integers they claim `d != 0`, `@divTrunc` and `@divFloor` also claim that the operands are not the minimum and -1, and the result is only known to fit its type. `@rem` and `@mod` make no minimum-by-minus-one claim, because Zig 0.17.1 defines both as 0 there, so the contracts spec now names only `@divTrunc` and `@divFloor` for it.
- `<<` and `>>` both claim that the amount is less than the bit width of the shifted type. The contracts spec named only `<<`, but Zig requires it of both. Zig already rejects a runtime amount whose type is wider than `std.math.Log2Int` of the shifted type, so the claim fails only in code Zig rejects, such as `tests/cases/shift_amount.zig.invalid`. By a literal amount `<<` wraps `a * 2^n` and `>>` is the floor of `a / 2^n`; by any other amount the result is only known to fit its type.
- `xs[i]` claims `0 <= i` and `i < xs.len`, or `i < n` on an array `[n]T`. The element is any value of its type: each read carries its own proofs, so two reads of the same element are not known to be equal. `xs[a..b]` claims `a <= b` and `b <= xs.len`, `xs[a..]` claims `a <= xs.len`, and the slice's length is `b - a`. Slicing an array, sentinels, compound assignment to an element, and assignment to an element of anything but a mutable slice are unsupported for now. Since nothing is known about the contents of a slice, a write has nothing to forget yet; D5's forgetting applies once contents are modelled, which task 4.5 does, and which also allows compound assignment to an element of a mutable slice.
- `@memcpy(dst, src)` on two slices with the same element type, `dst` mutable, claims `dst.len == src.len`. Anything else is unsupported, and overlapping slices are not checked.
- `unreachable` claims that its path is impossible: the facts on it contradict each other. An `assert(c)`, written `std.debug.assert(c)` or through a top-level `const assert = std.debug.assert;`, is `if (!c) unreachable`, with `c` as the claim in the message, so `c` is a fact after it. Task 3.7 makes the leading asserts the precondition.
- A goal with no atoms, such as the impossible path of `unreachable`, would get no facts from the relevance filter of D7, so for such a goal the procedure tries each group of facts connected through their atoms alone, and the arithmetic spec now says so. Facts that share no atom cannot contradict each other, so this proves the same goals as taking every fact, and unrelated facts still do not make it give up.
- Fourier-Motzkin eliminates first a column whose elimination is exact, one where every upper bound or every lower bound has coefficient 1, among those that stay within the limit, and then the one that leaves the fewest rows. Without this, `if (a == 255) assert(a +% 1 == 0)` stayed unproven: eliminating the quotient `k` first left only a rational solution, and the integer rounding that rules out `256 * k == 1` never came. This settles part of the open question on elimination order.

How contracts map to the core (Claude's calls, made in task 3.7):

- The precondition is the leading `assert` calls, the ghost `//@ assert(P);` blocks among them, and the ghost blocks right after them when the body is only asserts. Each condition that translates is an erased fact at the top of the body. A real assert stays in the body as `if (!c) unreachable`, whose impossible path is assumed rather than claimed, so the compiled check still guards callers zct cannot see. A real assert whose condition does not translate as a contract, such as one that calls a function, is still assumed in the body, without the fact; a ghost one is an error, since nothing else would state it.
- An `assert`, in the precondition or anywhere else, is `std.debug.assert` only where the file has a top-level `const std = @import("std");`, written `std.debug.assert(c)` or through a top-level `const assert = std.debug.assert;`, so a file whose `std` means something else does not get asserts it did not write. Zig forbids a local of the same name, so the top-level declarations settle it.
- A callee's type gains an erased pi for each condition of its precondition, after its parameters, and its return type becomes a `Subset` by its range and its postconditions. A call applies a hole per condition, whose claim is the condition with each parameter's name replaced by the argument's source in parentheses, as in `xs.len < xs.len`, and unpacks the result so that its range and postconditions are facts.
- Each call is a new value: the callee's type starts with an erased integer, and each call passes the next number. Without it, two calls with the same arguments were the same term, and zct proved `a == b` for `a = f(xs); xs[0] = a +% 1; b = f(xs)`, an assert that fails at run time. The contracts spec's caller scenario indexed `xs[count(xs, v) - 1]` after testing `count(xs, v) > 0`, which needed that assumption, so it now binds `count`'s result to a `const` first, and the spec now says each call gives a new value.
- `ensures` is claimed at each `return`, and at the end of a `void` function that falls off it, by a hole whose claim is the postcondition with the capture replaced by the returned expression's source in parentheses, as in `(xs.len + 1) <= xs.len`.
- A contract's expressions are a subset of Zig's, read with integer arithmetic, since only the checker evaluates them: comparisons, `and`, `or`, `!`, `true` and `false`; integer and float parameters, the capture, and the file's integer constants; integer and char literals; unary `-`; `.len` of a slice or an array; and `+`, `-` and `*`. Calls, indexing, `/`, bools and enums as values, fields such as `r.x`, and float ordering are unsupported for now. A callee whose contract uses them is not bound, and a call to it is an error that names it.
- On floats, `==` and `!=` are `Eq(Float(bits), x, y)` and its negation. That is not Zig's float `==`, which differs on NaN and on `0.0 == -0.0`; it stays sound because the arithmetic procedure reads only `Eq(Int, ...)` and nothing else proves an `Eq` goal, so a float equality is never proven and never used as a fact. The zig-subset float scenario is this case.
- A `trusted` function's contract is assumed by its callers, and its body is not checked. An unchecked or malformed callee gives a plain signature: callers get no precondition to prove and no postcondition to use.
- A `comptime assert(c)` is a fact after it, as Zig proves it at compile time. Obligations inside `c` are still claimed, which is redundant but sound.
- The file's integer `const` declarations, in the function's container or at the top of the file, are values a body and a contract may name: one with a literal value is that integer, and one with an integer type and any other value is a value of that type, so `const word: u32 = @sizeOf(u64);` is known to fit `u32` but not to be 8. This goes past the task, because the comptime-assert scenario needs a constant.
- A postcondition on an `E!T` function holds of its success value. Task 4.3 binds such callees; see its calls below.
- Task 3.9 names each trusted function in a note before the summary line.

How ghost code maps to the core (Claude's calls, made in task 3.8):

- Ghost code joins the statements it sits among: the statements of a ghost block before a statement come just before it, and those of a ghost block before a block's closing brace come last. So a ghost `if` or `switch` splits the rest of the function, as a real one does, and real code after it is translated once on each path. Each statement keeps the syntax tree it came from, the file's or its ghost block's, so messages point into the `//@` lines. The precondition's ghost blocks from task 3.7 are not translated again.
- A ghost `assert(c)` is claimed and is then a fact, as a real one is. A ghost `unreachable` claims that its path is impossible. Ghost code may also hold `const`, `if`, `switch` and blocks, with the expressions real code may use.
- A ghost `const` is a local that real code skips when it looks up a name. When real code names it and no real local has that name, the error is Zig's own, `use of undeclared identifier 'n'`, at the place the Zig compiler gives, since that compiler never sees the declaration.
- Ghost code may read real variables. It cannot change the program, which never runs it, so assigning a real variable, assigning an element, `@memcpy` and `return` are errors in it: `ghost code cannot assign the real variable 'x'`, `ghost code cannot assign 'xs[i]'`, `ghost code cannot write to 'dst'` and `ghost code cannot return`. The annotations spec named only assignment; it now names writes to memory and `return` too.
- Zig does not check ghost code, so a ghost `switch` on an integer without `else` tests every prong, and what is left is a claim that it cannot happen, `a prong matches x (switch)`. On an enum or a bool a missing prong is already an error.
- Unsupported in ghost code for now (provisional wording): `var`, calls, which wait for laws and lemmas in tasks 5.3 and 5.5, and `comptime`. When loops come in task 4.1, `break` and `continue` in ghost code must be errors, since they would change the real control flow.
- D4 says ghost code binds at 0, but for now a ghost `const` binds at many like a real one. A ghost `if` is a `match` whose prongs hold the real rest of the function, and the checker rejects a `match` at 0 whose prongs are not erased, so the translator keeps ghost names away from real code instead. Nothing is a resource yet, so this changes no result today. The use-counting pass of task 5.8 must not count a ghost read of a resource as a use, as the ownership spec says, so it revisits this.
- Ghost code after a `return`, or anywhere else on a path that never runs, is never translated, which is sound since no fact reaches it. A ghost `const` may shadow a real name, which Zig would reject; real code still sees the real one.

How diagnostics are printed (Claude's calls, made in task 3.9):

- A fact prints from the core value the procedure read, in Zig syntax with the literal on the right, as in `a + b <= 4294967295`: a variable by its name, a call by its callee and arguments without its number or proofs, or by the name of the `const` it is bound to when the `const`'s value is that call, and the value of an `if` or `switch` by its source. Without the `const` names, the two calls in `a = f(xs); b = f(xs)` both printed as `f(xs)`, so the note read `f(xs) != f(xs)`. The source of an `if` or `switch` is printed in full, however long.
- The known-facts note lists the facts connected to the claim through shared variables, as the procedure took them, and also the facts about the factors of a product, quotient or shift in the claim, which the decision does not need because it treats the product as a variable of its own. Without them, the note for `a * b` listed no facts. This widens the note only; the decision is unchanged.
- A claim with no integer variables, such as the path of an `unreachable` or a float equality, lists every fact the procedure tried, since it tries each group of facts alone. That is wider than the spec's "share a variable", and it shows noise such as a top-level `const` the function never names.
- The failing path of an `assert`, or of a ghost `switch` with no prong for some value, claims `Empty`, and the facts added on that path deny the claim. Its notes ask the procedure again with those facts as the denial: the known facts are the earlier ones connected to it, and the values satisfy both, so they break the claim. Until task 3.13 found it, the note listed the denial, such as `y <= x` for `assert(x < y)`, as a known fact and gave no values. `tests/cases/diagnostics.zig` covers it. An `assert` on a `bool` gets no values, since its denial has no integer variables.
- When the procedure gives up at its constraint limit, the error says so, `cannot prove {claim} ({kind}): the arithmetic procedure gave up`, and the note lists the facts it would have used. Only `tests/core/` covers this, not a case.
- A claim on a product often gets no counterexample note: the values nearest 0 that the procedure finds treat the product as a variable of its own, so they fail the check that computes each product from its factors, and no other values are tried. `a * b` in `tests/cases/arithmetic.zig` is such a claim. The spec allows an error without the note.
- The precondition note points at the `assert` word of the callee's leading assert, and the error at the call.
- Fix hints come for overflow, division and bounds errors, the kinds this task has. The unwrap hint came with optionals in task 4.3, and the loop-invariant hint for loops in task 4.1. The scenario on values that only satisfy weakened facts needs loops too, so task 4.1 verifies it.
- The summary line counts functions checked, trusted functions and, since task 4.8, calls to unchecked functions: `zct: 2 functions checked, 1 trusted, 0 unchecked calls`. A function whose check stopped at an unsupported construct still counts as checked. Calls from unchecked code come with task 4.10, laws proven with 5.1, the laws digest with 5.7, and ownership gaps with 5.9, which verifies the full "Summary of a run" scenario.
- Trust notes cover `trusted` functions, unchecked generics since task 4.6 and unchecked callees since task 4.8; ownership gaps come with 5.9. Every file's trust notes come after all files' other messages, just before the summary.
- An unsupported call to the standard library names the function and suggests a `trusted` wrapper with a contract. Since task 4.7, a call of a function in the contract table of D5 is checked, and every other standard library call gets this error.
- The case runner compares a case's notes and its summary line only when the case expects one, so the earlier cases keep their expectations.

How loops map to the core (Claude's calls, made in task 4.1):

- A `while` or `for` loop is a core `rec`, applied on entry. Its parameters are the locals the loop assigns, each with its type's range as two erased facts, then the iteration counter, the `n` of `invariant |n|`, with `0 <= n` and, for a `for` loop, `n <= ` its number of iterations, then an erased proof of each invariant. The assigned locals are found syntactically: a mutable local's name followed by `=` or a compound assignment operator, in the loop or in the ghost blocks inside it. So inside the loop and after it, such a local keeps only its range and what the invariants state, which is the weakened-facts scenario of the diagnostics spec: `flag` in `tests/cases/loops.zig` reports `x + 1` as a `u8` overflow with `x = 255`, which the program never reaches.
- The `rec` body decides the condition, or `n < count` for a `for` loop. The true path binds the captures, runs the body and the continue expression, and then calls the `rec` again with `n + 1`. The false path runs the loop's `else`, then the rest of the function. As with `if` (task 3.5), the rest of the function is translated on each path that reaches it: once where the condition fails, and once for each `break`. A `break` in a loop's `else` leaves the enclosing loop, as in Zig.
- Entry and each way back to the head, at the end of the body or at a `continue`, claim each invariant with the values at that point. The error is at the invariant, with a note naming the way back, `when the loop starts here`, `after an iteration that ends here` at the body's closing brace, or `after an iteration that continues here` at the `continue`. The contracts spec asked for a note naming the end of the body; a `continue` names its own place instead.
- The ranges of the arguments and the counter's bounds are holes that the translation knows hold and never reports: each argument is a value of its type, and the counter only goes round while `n < count`.
- A loop's `decreases e` is claimed at each way back as two obligations at the `decreases` line, `e >= 0` on the values at the head and `e decreases`, `e` now less than at the head. The contracts spec's `e >= 0` is checked only where the loop goes round again, which is all termination needs. A `for` loop without `decreases` gets the `rec` measure `count - n` and no obligations, as it always ends. A `while` loop without one gets no measure.
- The core `rec` now takes an optional measure. The checker checks a `rec` body with the definition bound to an unknown value of its type, so it never unfolds it, and it does not check the measure; the translation's obligations above prove it. The normalizer unfolded any applied `rec` one level, measure or not, until task 4.2, which leaves one without a measure folded (D6).
- A `for` loop iterates over slices, arrays and ranges. Each input with a length claims that it equals the first one's, `ys.len == xs.len (unequal lengths)`, at the second input, since Zig traps when they differ. A range `a..b` claims `a <= b (range start after end)` unless both ends are literals in order. An item capture is a read at the counter, whose bounds hold without a claim. A range capture is the start plus the counter, assumed to fit `usize`, as an unbounded range counts no further than another input's length. Pointer captures, `while` captures, `inline` loops, loops in ghost code, a `for` with only unbounded ranges, and `break` or `continue` with a value are unsupported for now. `break` and `continue` in ghost code are errors, `ghost code cannot break` and `ghost code cannot continue`, as task 3.8 required.
- Deferred to task 4.5, and done there: the contracts spec's fact `x == xs[i]` inside `for (xs, 0..) |x, i|`. Slice contents were not modelled yet, so each read was a value of its own, and the capture and `xs[i]` were not known to be equal. The fact `i < xs.len` holds.
- Deferred to task 4.2, and done there: `decreases` on a recursive function, which the contracts spec's termination requirement covers. Task 4.2 classifies functions by their measures, so it checks function measures too.
- Inside a loop, the bounds, division and overflow hints add `or state a loop invariant`. An obligation inside a loop keeps the names its locals had there, so its notes print `n` and the loop's variables rather than the names after the loop. The counter takes the name of a range capture that starts at 0, or else of an invariant's capture, or else `n`, or `n2`, `n3` and on when a binder in scope, a constant, an identifier of the function or a name in its annotations already uses `n` (an outer loop's counter or a local), so that a note never shows two values under one name. The first version always used `n`, which clashed; it was fixed after task 4.3.
- The case `sum` in `tests/cases/loops.zig` wrote its precondition as `xs.len <= 16843009`, which is `std.math.maxInt(u32) / 255`, until task 4.7 let it write the latter. The off-by-one case asserts `xs.len < 1000`, so that `i += 1` cannot overflow and the only error is the read. In `tests/cases/annotations.zig`, `count` now checks clean, and `last` gains `//@ invariant i < xs.len`, since without it `i + 1` may overflow under the weakened facts.
- Found while writing the cases: `while (i + 1 < xs.len)` without an invariant reports a `usize` overflow on `i + 1`, which is correct under the weakened facts.

How totality and function measures work (Claude's calls, made in task 4.2):

- `src/totality.zig` classifies every function of a file before translation. Its call graph is syntactic: a call `f(...)` names `f` in the caller's container, or else at the top of the file, as the translator finds callees, and a call in a function nested in another's body belongs to the innermost one. Functions that call each other in a cycle form a group, found with Tarjan's algorithm; a function is recursive when it calls itself or shares a group.
- A function is total when it has no unmeasured loop and its recursion, if any, has a measure: every function of its group is checked and has a `decreases`. An unmeasured loop is a `while` without `decreases`, `inline` ones included, or a `for` over open ranges only, such as `for (0..)`, which the translator rejects anyway. As the proofs spec says, callees do not count: a total function may call a partial one. Failed proofs do not change the classification either: a measure that does not decrease is an error from the translator, and the function stays total here. Totality is used from task 5.2, where total callees unfold in laws.
- At each call from a function with a measure `m` to a function of its group, the translator claims two obligations at the call, of kind `recursion measure`: `m >= 0`, and the callee's measure with the arguments put in `< m`. The note `measure of '{name}' declared here` points at the measure the claim is about. A loop reports at its `decreases` line instead, as it has no call. Like a loop's `e >= 0`, `m >= 0` is claimed only where the recursion goes round again. A failed claim is a fact afterwards, as everywhere, so in `rise` in `tests/cases/recursion.zig` the failing `n >= 0` hides the second claim, since that fact contradicts `n < 0`.
- A call from a function with a measure to a function of its group that zct does not check, or that has no measure, is an error at the call: `cannot prove the recursion ends: zct does not check '{name}'` or `cannot prove the recursion ends: '{name}' has no 'decreases'`. Only the caller with a measure reports it. A group without any measure is no error: its functions are checked for every other claim, and they are partial.
- A callee measure zct cannot translate makes the call claim nothing about it; the callee's own translation reports the measure. A float measure is the unsupported construct `'decreases' of a float`, since the arithmetic procedure works on integers, and a second `decreases` on a function is `a second 'decreases'`, which ends its translation as it does for a loop. A `decreases` on a function that is not recursive is translated, so its errors show, and claims nothing.
- The normalizer leaves an applied `rec` without a measure folded, as a neutral term (D6). A recursive call goes through the callee's lambda, typed by its signature and contract, so only loops become a `rec` today.
- Which functions zct checks moved from the translator to `annotations.status`, so the classifier and the translator agree on it.
- In `tests/cases/annotations.zig`, `contains` under `//@ decreases xs.len` now checks clean, since `xs[1..].len < xs.len` holds when `xs.len > 0`.

How optionals and error unions map to the core (Claude's calls, made in task 4.3):

- `?T` is `Option(T)`, `union(enum) { none, some: T }`, and `E!T` is `Result(E, T)`, `union(enum) { err: E, ok: T }`. Error sets are opaque: an error is a value of an empty record, so zct knows that a value is an error but not which one. A `switch` on an error, as in `catch |e| switch (e)`, is unsupported. `?T` and `E!T` coerce only to a type with the same payload type, and an error to any error union.
- `x.?` claims `x != null`, of kind `null unwrap`, with the hint `to fix: test 'if (x != null)' first, or use 'orelse'`. `if (x != null)`, an early `if (x == null) return`, `if (x) |v|` and `orelse` prove it. A local narrows, and since task 4.4 a field of one, such as `p.label`: after a test, `x.?` on it is its payload. A pointer capture `|*v|`, `if (eu) |v| else |e|` and `while (x) |v|` are unsupported for now.
- `try`, and a `catch` or `orelse` whose right side returns, breaks, continues or is a block, are handled only at the top of a statement: the operand of `return`, the value of a `const` or `var`, the right side of an assignment, or a statement of their own. There the statement and the rest are translated once for the payload, and the other variant returns the error, for `try`, or runs the right side. A `try` inside a larger expression, as in `1 + try f(x)`, is unsupported. A `catch` or `orelse` block whose payload is not `void` must end in `return`, `break`, `continue` or `unreachable`, read from the syntax; Zig rejects one that can end, and zct reports it unsupported. `catch {}` on a `!void` call goes on to the rest.
- Elsewhere, `catch v` and `orelse v` are values, and `v` must have the payload type, so `f(x) catch null` in a function returning `?T` is unsupported for now. An `if` without a type whose prongs are a value and `null` is unsupported unless another prong is optional. `catch unreachable` claims that the call is not an error, of kind `unreachable`; zct knows nothing about when a callee fails, so this claim always fails for now. `orelse unreachable` gives the generic `unreachable` claim.
- An `E!T` function's `ensures` holds of its success value: `return v` claims it of `v`, `return error.X` claims nothing, `return f(x)` and `return try f(x)` claim it of `f`'s success value, and a `!void` function claims it where it falls off its end. A caller gets `f`'s postcondition as facts about the payload only where it unwraps the call itself with `try` or `catch`, or returns it. A call bound to a `const` and unwrapped later gives no facts. The facts are assumed holes, like the callee's range.
- The payload of `const v = try f(x)` prints as `v`, like a `const` bound to a call in task 3.9, and other payloads print as their source in parentheses, such as `(try f(x))` or `(i orelse 0)`. A capture prints by its name, and the payload a test narrows as `x.?`. For that, every obligation now keeps the names of all its binders, not only the loop ones.
- A claim that puts an `orelse`, `catch`, `if` or `switch` beside an operator, such as an index or a slice bound, puts it in parentheses: `(i orelse 3) < xs.len`. The same was wrong for `if` and `switch` before. The `for` length check's text also puts a start like `i + 1` in parentheses, as in `xs.len - (i + 1)`, which read `xs.len - i + 1` before.
- The contracts spec's unchecked-unwrap scenario unwraps `std.mem.indexOfScalar`, whose contract comes with the table in task 4.7. Task 4.3 verifies the same unwrap on a `?usize` parameter, and 4.7 verifies the scenario as written, in `tests/cases/std_library.zig`.
- `defer` and `errdefer` wait for task 4.11.

How structs and tagged unions map to the core (Claude's calls, made in task 4.4):

- A `struct` is a record of its fields, and a `union(enum)` a sum of its variants with their payloads, found by name like an enum. A union variant written alone, such as `none`, has no payload. A field may have any type zct translates, another struct or union included. A container that contains itself, `packed` and `extern` containers, a union with no tag or with an explicit one such as `union(Tag)`, `comptime`, aligned and tuple fields, `@This()` and declarations such as `Shape.none` are unsupported.
- `p.x` reads a field. A literal, `.{ .x = 1 }` or `Point{ .x = 1 }`, gives each field its value or its default, and a default is translated where the struct declares it. An unknown, repeated or missing field is unsupported, and so are a union literal without exactly one field and a variant with a payload written without one, as in `.circle`.
- `p.x = v` and `p.x += v` on a `var` rebuild the struct with the new field, so the other fields keep their values and facts. Assigning a field of a union, as in `u.circle = 3`, is unsupported: Zig allows it only on the active variant, which would need a claim of its own.
- Reading `u.circle` claims that `circle` is the active variant, of kind `inactive union field` (provisional wording), with the claim `u == .circle`. A `switch` on the union, `if (u == .circle)` and `if (u != .circle)` prove it, and a capture `|r|` is the payload. A prong, or a branch of `==`, is translated once for each variant it covers, `else` included, and narrows the union to that variant, so `u.circle` in it is the payload. What narrows is a place, a local or a path of fields from one such as `g.shape`. A `switch` or `==` on a union whose variant is known, such as one from a literal, a test or an assignment, translates only the live prong.
- Assigning a field forgets what was narrowed at that path or under it, and keeps what the assigned value says, so after `g.shape = .{ .square = 3 }`, `g.shape.square` needs no test. Assigning the whole local, or assigning it anywhere in a loop, forgets all of it, the known variant included. Before the fix in this task, a union assigned in a loop kept the variant it had before the loop.
- A struct literal keeps nothing about its optional or union fields: after `const p: Point = .{ .x = 1, .label = 3 }`, `p.label.?` still needs a test. A union literal does keep its variant and payload.
- `==` between two unions, a capture on `else`, a tag capture `|v, tag|`, a pointer capture `|*v|`, method calls such as `q.get()` and fields in a contract are unsupported for now.
- ⚠️ The notes of a claim about a struct literal's fields list facts with no variable, such as `0 <= 3, 3 <= 255`. They are true and harmless, and stay until a later cleanup.

How pointers and memory map to the core (Claude's calls, made in task 4.5):

- `*T` and `*const T` are `Ptr(T)` and `PtrConst(T)`. `p.*` is the new built-in `load(T, p, m)`, and `p.f` a field of it, as Zig dereferences there. `xs[i]` is `at(T, xs, m, i, l, u)`, which now takes `m` too. `m` is erased: it is the version of the memory of `T`, which holds what slices and pointers to values of `T` point at. The translator keeps one local per type for it, named `(memory)`, which no code can name, whose value is a number that is used once. A write that may reach a value of `T` gives that memory a new number, so a read before the write and one after are different terms, and no fact about the first speaks about the second. A type's memory is made where a path first reads it, with a number no fact mentions.
- The checker compares two reads with `at` or `atArray` without their proofs of the bounds, so two reads of one element in one version of memory are equal. That gives the fact `x == xs[i]` deferred from task 4.1 (`captured` in `tests/cases/memory.zig`), until a write (`capturedThenWritten`).
- A write reaches every memory whose type overlaps the one written: the same type but for `const` in slice and pointer types, since Zig lets a `[][]u8` pass for a `[]const []const u8`, or a type that holds the other as a field, variant, payload or element, but not behind a slice or pointer. So a write through a `*u32` forgets `Pair` memory, and a write of a whole `Pair` forgets `u32` memory. Values of types that do not overlap never share memory, which holds while `@ptrCast` is unsupported and task 5.15 keeps it out of checked code. Lengths are not memory, so every write keeps them.
- After a write, an integer written is known, so `xs[i] = 5; assert(xs[i] == 5)` holds, and a write to a field keeps the integer fields beside it. Other facts about the memory of that type are lost. Only integers are kept this way.
- `xs[i] = v`, `p.* = v`, `p.f = v`, `p.f.g = v` and their compound forms write memory. A write through a `*const` is the unsupported construct `assignment through '*const T'` at once, where Zig rejects it only once the function is used.
- A call may write what its mutable slice and pointer arguments reach, at any depth, so the memory of each type it may reach takes a new version. A `[]const T` argument writes nothing. `@memcpy` writes what its destination points at; overlapping slices are still not checked.
- `&x` is supported only as a direct argument of a call for a pointer parameter, with `x` a local, outside an arm of an `if`, `switch`, `orelse`, `catch`, `and` or `or` that yields a value. It is `addr(T, k)`, the new built-in, with a number `k` used once, and the notes print it as `x`. What it points at is `x`, which no slice or pointer from before points at, so the call writes no memory through it. For a mutable pointer, `x` is `load(T, addr(T, k), v)` after the call, with a new `v`: only its type is known. For a `*const` pointer, `x` keeps its value, and a `const` local always does.
- A local whose address a call took has escaped, since the callee may keep the pointer in memory it reaches, or return it. A write that may reach the local's type forgets it as above, along with what tests showed about it or its fields, such as `x != null` (`escapedNarrowed`, `escapedFieldNarrowed`); an assignment to it, a field of it included, gives the memory of every type that overlaps its own a new version, and so does a new `&x` for a mutable pointer, since the pointer kept may read what that call writes. A local never stops being escaped, so this forgets more than it must. Found while writing the cases, before the commit: without it, `keep(b, &x); x = 0; poke(b); assert(x == 0)` checked clean and failed at run time. The cases from `escaped` to `escapedAnd` in `tests/cases/memory.zig` each checked clean before the fix, and each fails when run.
- A loop's variables also include every memory and every escaped local when the loop may write, so they hold only their types inside and after it. Whether it may write is read from its tokens, erring towards yes: an assignment to an element, to `p.*`, to a field through a pointer or to an escaped local, `@memcpy`, or a call of a function that has a parameter it may write through, even in a path that never runs. For a generic function or a function of the std table, the parameters' types are those of the call's instance once the call is translated; before, each `comptime T: type` parameter takes its argument's type, and an `anytype` parameter, or one whose type zct cannot tell, counts as one it may write through. (Before this, generic calls were missed, and a loop calling one that writes kept facts it had to forget: a soundness bug from task 4.6, fixed after 4.7a.) A mutable local whose address the loop takes escapes from the loop's start, since a later pass may write through the pointer an earlier one kept. Contracts and invariants never read memory, so memory first read inside the loop needs no parameter.
- An arm of a join that writes memory makes every memory take a new version after the join, and forgets every escaped local, since what an arm changes in its locals is lost at the join. A memory first made inside an arm is lost with it, which is sound: it is made again with a new number.
- A read prints as its place in the notes: `xs[i]`, `p.*`, `x` for `addr`, or a field of one, with each dereference written out, as in `b.*.p.*`. When the facts read one place in two versions of memory, the older read prints with ` (earlier)`. ⚠️ With three versions or more, two older reads print alike, as in `b.*.p (earlier).* (earlier)`, and the range facts of a newer read are sometimes missing from the known facts. Both are harmless and stay until a later cleanup.
- Unsupported for now (provisional wording): `&` of anything but a local, as in `&xs[i]` and `&s.f` (`'&' of '{text}', which is not a local`); `&` anywhere but a call argument for a pointer parameter, `const p = &x` included (`'&' other than for a pointer argument of a call`); `&x` in an arm of a join (`'&{name}' inside an expression that branches`); pointer captures `|*x|`; `[*]T`; indexing through a `*[n]T` and passing one for a `[]T`; pointer `==`; a field assignment through a pointer field, as in `o.q.a = v`; a type that reaches itself through a pointer, as `Node` with `next: ?*Node` does; and global `var`s. A dereference in a leading `assert` makes no precondition, and stays assumed in the body, as a call does there since task 3.7.
- A call writes only what its arguments reach. A callee that writes through a pointer kept in a global is not seen, which holds while checked code cannot name a global `var` but not for unchecked callees, and the README lists it.

How generic functions are checked (Claude's calls, made in task 4.6):

- A function is generic when it has a `comptime T: type` or an `anytype` parameter. zct does not check its body on its own. A call from checked code makes an instance, with each `T` bound to the type the call passes and each `anytype` parameter to the type of its argument, and zct checks the body once per instance, as Zig compiles it once per instance. Two calls with the same types make one instance, checked once. Types are the same when they have the same values, so `u64` and `usize` make one instance, and so do two error unions with the same payload, since zct does not model error sets; the note then names the first call.
- The call takes the callee's type in that instance: its parameter types, return type and contract, with `T` read as the type bound to it. A call of a trusted or unchecked generic function does the same, and makes no instance to check. An instance may call other generic functions, or itself with other types; their instances are queued after the file's functions and checked in order.
- Each error found in an instance is followed by the note `when '{name}' is called here with {bindings}` (provisional wording) at the call that made the instance, with bindings such as `T = u8` or `@TypeOf(x) = []const u8`, so an error repeats once for each instance where it occurs. The note names only that call, not the calls that led to its caller.
- The summary counts a generic function once, however many instances it has. A checked generic function that no checked code calls gets the summary note `'{name}' is unchecked: no checked code calls this generic function` (provisional wording) at its `fn`, which moves unchecked generics from task 4.8 to this task. Generic functions that checked code calls only through unsupported calls are listed too, since none of their instances is checked.
- `@TypeOf(x)`, for a parameter `x`, names the type of `x` in any function, generic or not. A function sees only its own parameters there: binding a callee's parameter types does not change what `@TypeOf(x)` means in its caller, and `@TypeOf` of a local is unsupported for now.
- A generic function has at most 32 instances. One that calls itself with an ever larger type, such as `grow(?T, ...)`, has no end of them, and Zig never ends compiling a call of it either. The call that would make a 33rd instance is the unsupported construct `call of '{name}', which would make more than 32 instances of it`. The limit is per function, since each instance of such a function nests its types deeper and takes longer to check than the last: a limit of 256 for a whole file took 12s on that one function.
- `Type.same`, which slices and arrays use to compare element types, now walks the two types once. It checked that each coerces to the other, which takes time exponential in how deep types nest, and the instances above nest them 32 deep.
- Unsupported for now (provisional wording): a `comptime` value parameter and a `noalias` parameter, in a generic function or not (`call of '{name}', which has a '{word}' parameter` at a call of a generic one, `'{word}' parameter` in a function's own body); `&x` for an `anytype` parameter (`call of '{name}' with an address for its 'anytype' parameter '{name}'`); and a parameter or return type that zct cannot translate in the instance (`call of '{name}', whose parameter '{name}' has type '{type}'` and `call of '{name}', whose return type is '{type}'`). A call that zct translates twice, in a loop's condition or a value's `if`, must pass the same types both times (`call of '{name}' with other types on another path`). Both translations give the same types today, so no case reaches this error; it guards a later change.
- The value of an `if` keeps only the range of its type, as above, so `return if (a > b) a else b;` does not prove `ensures |r| r >= a`, generic or not. `tests/cases/generics.zig` writes `max` with statements instead.

How the standard library is checked (Claude's calls, made in task 4.7):

- The contract table is a Zig file, `src/std_table.zig`, which zct embeds and parses. It declares each function as a `trusted` wrapper would, with its `//@ ensures` lines and no body, inside containers that give its path under `std`, such as `mem.indexOfScalar`. Zig never compiles it, and `zig fmt --check` keeps its syntax. It reuses the parser, the type translation and the contract translation instead of signatures written in the translator.
- A call reaches a table function through `std`, as the file names it with `const std = @import("std");` at its top, or through a `const` alias at the top of the file or of the function's container, such as `const mem = std.mem;` or `const maxInt = std.math.maxInt;`, followed up to 8 aliases deep. Zig lets no local shadow these names. A call into `std` that the table lacks is the unsupported call of task 3.9, with its `trusted` hint: the `std.sort.pdq` scenario. A file that imports `std` inside a container rather than at its top is not recognized.
- A call of a table function is a `Site`, as a call of a generic function is since task 4.6: a lambda bound at the top, whose type the call fills in (`instantiate`), with the declaration's types read from the table's tree (`declType`) and `T` bound to the call's type argument. `eql` promises nothing beyond its type.
- What a table function that returns an optional ensures, as `|i| i < slice.len` of `indexOfScalar`, holds of the payload. zct assumes it where the payload is taken: `if (r) |i|`, `orelse return`, and `.?` after a null test, directly or through a `const` (`Promised`). `x orelse 0` gets no fact, since its value may be the default. Only table functions promise anything of a payload this way.
- `maxInt` and `minInt` return `comptime_int`, and zct evaluates a call of either for the integer type it names, as Zig does at compile time, in code and in contracts (`evaluated`, `constantIn`). In a contract, the argument must be a type's name, and `/` works only on known values that are not negative, as Zig allows on `comptime_int`.
- `@min` and `@max` are the new core built-ins `min` and `max`, which no rule reduces. The type of `min(x, y)` says that the result is at most `x`, at most `y`, and equal to one of them, a `union(enum)` of two `Eq` proofs; `max` has the bounds the other way. More than two operands nest, and two literals are computed. The result type is Zig's, `std.math.IntFittingRange` of the bounds, where an operand Zig knows at compile time counts as its value and any other as its type's range: `@min(x, k)` is a `u8` for `const k: u16 = 200`, `@min` of two `usize` values is a `u64`, and literals alone give a `comptime_int`. A Zig 0.17.1 probe confirmed these types.
- Whether Zig knows an operand at compile time comes from the new field `Local.known` and `comptimeKnown`: a literal, a file constant, a `const` with a known value, an array's length and arithmetic on known values are known; a parameter, a `var`, a `for` capture and a call of a function that is not `inline` are not. zct cannot tell for a field, a payload's capture, the value of an `if`, or a call of an `inline` function, so such an operand is unsupported, since a wrong guess would give the wrong type and so wrong overflow checks.
- Rejected: an unknown `Int` with assumed facts, which the checker would meet as a goal with no arithmetic in it; and the built-in `fit`, which would give `@min(b, a)` and `@max(a, b)` the same value.
- Unsupported for now: `@min` and `@max` on floats, with a `u0` result or a result wider than 64 bits, and in contracts.
- Mutants kept: removing `knownBoth`'s null case survives, since it only matters for an operand whose value zct folds to a literal while Zig may not know it, and lowering a runtime operand's upper bound by one survives, since it changes the type only for a `u1` operand.

Allocators and containers (Claude's calls, made in the second part of task 4.7):

- The table declares types as well as functions: `mem.Allocator` and `heap.ArenaAllocator` are structs, and `ArrayList` is a function `fn ArrayList(comptime T: type) type` whose body is one `return struct { ... };`, as std writes it. zct reads a table type where the file names it, as `std.mem.Allocator` or `std.ArrayList(u32)`, through `std` or an alias (`tableType`, `tableGeneric`). A struct of the table carries its type arguments, so `ArrayList(u8)` and `ArrayList(u32)` are different types (`Type.Struct.same`). Its fields are the ones the table declares, `items` and `capacity` for `ArrayList`, so a literal of it is unsupported, since std's struct has more.
- An alias of a type is any `const` with no declared type whose value is a type, such as `const Allocator = std.mem.Allocator;`. This also makes `const Idx = u32;` work in the file (`aliasedType`). `const T: type = u32;` stays unsupported.
- A method call `x.f(...)` is a `Site` with `method` set when `x` is a single name that is not `std` or an alias of a std container. Its declaration is known only once `x`'s type is, when the call is translated (`methodDecl`): `x` must be a local or a parameter whose type is a struct of the table or a pointer to one, and `f` a function of that struct. The receiver is the first argument, `&x` when `f` takes a pointer and `x` is not one, as Zig passes it (`receiverArgument`). A pointer receiver for a method that takes a value, which Zig dereferences, is unsupported, and so is a field receiver such as `h.list.append(...)`. A method of the file's own types stays unsupported, as in task 4.4.
- A method that takes its receiver by pointer, `append`, `deinit` and `allocator()`, is a call with `&x` as task 4.5 has it: zct forgets the receiver after the call, so no length survives `append`, and `x` escapes. A loop that calls one escapes the receiver from its start, as it does for `&x`, and its scan for writes looks up sites before the file's functions and never takes `x.f(` for the file's function `f`. Before methods, that mix-up could only add writes; with them, a file function `deinit` with no pointer parameter would have hidden a loop's `list.deinit(gpa)`.
- `.empty` is a value of its type that zct knows nothing about, as if loaded from memory at a new address (`tableConstant`), and the table checks that its declared type is the struct's own.
- `Allocator` and `ArenaAllocator` have no fields in the table, so passing one by value writes nothing that checked code can read. `free` and `destroy` take `anytype`, as std's do, so each call instantiates them, and a loop that calls one may write. `ArenaAllocator.deinit` forgets nothing about the arena's allocations; reading one after it is the error of task 5.13.
- Unsupported for now: `std.heap.page_allocator`, `std.testing.allocator` and other std values, and the methods the table does not declare. The table grows as the examples need it.
- Mutants kept, all equivalent for code that Zig compiles or for the table as it is: ignoring a table struct's type arguments in `same`, dropping the count check in `tableGeneric` or the type check in `tableConstant`, not binding the struct's type arguments when deciding whether a method may write (every `ArrayList` method takes `*Self` first, which already writes), a method whose receiver is declared inside the loop counting as no write, binding `a.b.f(` as a method site (it fails with the same error), and dropping the guard that keeps `x.f(` from the file's `f` in the write scan (it only adds writes, since sites are looked up first).

Calls to unchecked functions (Claude's calls, made in task 4.8):

- A call from checked code to an unchecked function, or to one whose annotations do not parse, counts once in the summary, however many paths or generic instances translate it, since zct keeps the calls by node (`File.unchecked`). A call counts once zct has found its callee, so a call that is unsupported because zct cannot read the callee's return type does not count. Calls of trusted functions and of the std table do not count, since a contract covers them.
- Each unchecked function that checked code calls gets one note at its `fn`, among the trust notes: `'{name}' is unchecked: zct assumes only its signature where checked code calls it` (provisional wording).
- A return type needs comptime evaluation when a call, a builtin call, an `if`, a `switch`, a block or `comptime` names it, at its top or inside an optional, an error union, a pointer or an array type, such as `Pair(u8)`, `?Pair(u8)` or `[@sizeOf(u32)]u8` (`comptimeType`). A call of a function with such a return type is the unsupported construct `call of '{name}', whose return type '{type}' needs comptime evaluation`, with the `trusted` hint of task 3.9. A return type zct cannot read for another reason keeps the wording of task 4.6, `call of '{name}', whose return type is '{type}'`, now with the same hint. Both apply to generic and non-generic callees (`returnTypeError`).
- A function with a `comptime` value parameter, as in `fn pick(comptime big: bool) if (big) u64 else u8`, still gets no signature, but a call of it gets the error above when its return type needs comptime evaluation (`Translation.unreadable`). Before, it was the generic `call to '{name}'` of task 3.9, which a call of such a function keeps when its return type needs none, as in `fn times(comptime n: u8, x: u8) u8`, and which a call of any other function zct has no signature for keeps too.
- `@TypeOf(x)` of a parameter and an alias such as `const Word = u32;` need no evaluation, since zct reads them as tasks 4.6 and 4.7 have it. Narrowed: an alias whose value would need evaluation, such as `const T = if (big) u64 else u8;`, gets the plain `whose return type is 'T'` error, since zct does not look through the alias to tell why it cannot read it.
- Mutants kept: dropping `returnTypeError`'s guard for a quiet translation survives. It is equivalent in every case so far: a leading `assert` that calls `pick` reports the same single error with or without the guard. It stays to match the other error helpers, which never report while quiet.

### D6. Normalizer, not interaction nets

zct normalizes core terms with its own evaluator in Zig. Calls on variables unfold one level, and only total definitions unfold, so checking always ends. Since task 4.2, an applied `rec` without a measure stays folded, and one with a measure unfolds one level.

Claude's call, accepted by Chris on the condition that M5 compares the two ("if we never forget to compare i'm fine with it"). abstract-algorithm and optlam leave out Lamping's oracle, so they cannot evaluate every λ-term: abstract-algorithm fails on terms that copy a copy of themselves, and optlam handles only terms typeable in elementary affine logic. A checker that hangs or returns a wrong normal form proves nothing. Bend 2 itself dropped HVM for its checker; its `--verdict` kernel is formalized in Lean.

⚠️ Not measured: checking time should go to the arithmetic procedure, because laws unfold one level at a time, which leaves optimal sharing little to save. M5 measures it.

### D7. Arithmetic procedure

Fourier-Motzkin elimination over the rationals, with `a < b` read as `a + 1 <= b`: if the facts plus the negated goal have no rational solution, they have no integer solution, so a proof is sound. A constraint whose coefficients share a factor is divided by it, with its bound rounded down, which is sound because atoms are integers and keeps coefficients small. Atoms are variables, `len(xs)` and any non-linear subterm. Conjunctions split; disjunctions split into cases up to a fixed limit.

Fourier-Motzkin can grow exponentially, so the procedure gets only facts connected to the goal through shared variables, and stops at a fixed constraint limit. Stopping is an error, never a pass. A goal with no variables, such as an impossible path, is tried against each group of connected facts alone (task 3.6).

Two rows with the same coefficients are one, with the lower bound, and the limit counts the rows each step keeps, not the estimate made before it (task 4.1). Without this, the binary search of `tests/cases/loops.zig` gave up on its index, its invariant and its measure at the limit of 256, though 512 proved them all: its eliminations repeat rows and make rows without atoms. The limit stays 256.

Counterexamples (Claude's call): when a hole stays unfilled, the procedure picks integer values by back-substitution through its elimination steps and keeps them only if the facts and the negated goal evaluate to true on them, products included.

Alternative: simplex. Allowed if it stays sound; Fourier-Motzkin is first because it is short and its elimination steps give counterexamples directly.

### D8. Ownership passes

Two passes per checked function, after type checking, over the translated control flow. ⚠️ Not measured: neither calls the arithmetic procedure, so both should cost little next to it.

- Use counting. Each resource binding has multiplicity 1 and must be used up exactly once on every path. Sources: allocations from `alloc`, `create` and `dupe` on a general allocator, `.empty` or `init` of a type with `deinit`, and return values a callee hands over. A copy moves the value; a later use of the source is a use after move.
- Parameter ownership is inferred: a checked function takes ownership of a parameter when every path uses it up, borrows it when no path does, and is in error when only some paths do. Mutually recursive functions are solved together; the answer per parameter is one bit and only flips from borrow to take, so iteration ends.
- Borrow dataflow. Each `&x`, slice, `.items` and borrowed argument creates a loan on its owner, shared or mutable. A loan is live while any value derived from it is live, computed by liveness analysis, which gives non-lexical lifetimes. Mutating, growing, moving, freeing or deinitializing an owner with a conflicting live loan is an error.
- Returned borrows come from the one parameter they can come from; `//@ ensures |r| borrows(r, p)` picks one when several qualify. `borrows` is a built-in spec function, part of the contract, so it is in the digest for `pub` functions.
- Allocators. Claude's call: an allocator from `arena.allocator()` on a local `std.heap.ArenaAllocator` is an arena; any other `std.mem.Allocator`, parameters included, is general. Arena allocations need no free, carry a loan on the arena, and end at `arena.deinit()`.
- Fields. Claude's call for the open point of the earlier draft, structs that hold a borrow: in a type with `deinit`, a field that `deinit` uses up directly, by `free`, `destroy` or the field's own `deinit`, is owned. Every other pointer or slice field holds a borrow, and a struct value carries the loans of those fields while it is alive. A struct whose fields borrow from more than one owner needs `trusted` in v1. For std containers the table says which parts are owned.
- Uniqueness. An allocation is unique until it is borrowed past the statement that borrows it, or stored. Unique writes keep facts about other memory, which narrows the slice-write gap for owned buffers.

### D9. Laws digest

The digest hashes a canonical form: for each covered item, its file path relative to the common root of the given paths, then its tokens joined by single spaces with plain comments and ghost proof lines left out, items sorted by file then by source order. Claude's call: the hash is BLAKE3 from `std.crypto`, stored in full in `laws.digest` and shown as its first 8 hex digits in the summary, so a shortened display cannot be matched by an agent searching for a collision.

### D10. Build integration and tests

zct is a Zig package exposing the `zct` artifact. A consumer adds:

```zig
const zct = b.dependency("zct", .{});
const check = b.addRunArtifact(zct.artifact("zct"));
check.addArgs(&.{ "check", "--expect-digest" });
check.addFileArg(b.path("laws.digest"));
check.addDirectoryArg(b.path("src"));
b.step("check", "Prove //@ annotations").dependOn(&check.step);
```

Tests:

- `tests/core/`: core terms built in Zig tests, from M1.
- `tests/cases/`: annotated Zig files, each with the diagnostics it must produce in `// expect:` comments, compared by a runner in `zig build test`.
- `examples/bugs/`: pairs of a buggy file and its fixed twin: off-by-one loops, overflow in averages and sums, unchecked `.?`, slicing past the end, division by a value that can be zero, a broken law, a leak, a double free, a use after free, a pointer to a local returned, and the moved `ArrayList` buffer.
- Every Zig file in `tests/` and `examples/` also compiles and runs with plain `zig test`, which shows annotations never change what Zig builds.
- A case that must not parse, such as one for a parse error, ends in `.zig.invalid` instead of `.zig`, so neither `zig build test` nor `zig test` tries to compile it (Claude's call).
- A buggy file in `examples/bugs/` is `<name>.zig`, with the error at its seeded line in an `// expect:` comment, and its fixed twin is `<name>_fixed.zig`, with none. The `tests/cases/` runner also runs on `examples/bugs/`, so `zig build test` checks both (Claude's calls, task 3.10). Each buggy file's test calls it only with values that do not trap, and each seeded bug traps when run on the values zct reports.
- Found while writing the twins (task 3.10): `@as` is unsupported, so `average_fixed.zig` widens through a typed `const` instead of `@as(u64, a)`, and the procedure gives up on the bit-trick average `a / 2 + b / 2 + (a % 2 + b % 2) / 2`, a correct function that zct reports as unproven.
- `examples/consumer/` is the sample consumer project of the cli spec. It names zct by path, `../..`, where a project outside this repository names a URL and hash. Its install step waits for `check`, so a program zct rejects is never installed, and `mise run ci` builds it, which catches a break in the package (Claude's calls, task 3.12). Its check runs `zct check src` without `--expect-digest laws.digest`, which waits for the laws digest in task 5.7.
- The consumer's build writes `.zig-cache/` and `zig-out/` inside `examples/`, so the root build's walk skips the folders Zig writes, `.gitignore` ignores them at any depth, and `zig build bench` gets the files of `examples/` one by one from that walk instead of the folder, since zct itself checks every `.zig` file under a folder it is given (Claude's calls).
- The README's example is the case file `tests/cases/readme.zig`, shown whole, so the case runner checks what zct prints for it. `tests/readme.zig` fails unless the README holds that file as it is; it reaches `README.md` as the module `readme`, since a file outside `tests/` can only be embedded as a module (Claude's calls, task 3.13). The README's consumer snippets are copies of `examples/consumer/` that no test checks.
- The README lists the gaps known at M2, which differ from the full list of the zig-subset spec, verified in task 7.5: calls into the standard library are errors until the table in task 4.7, unchecked callers get no warning until task 4.10, and slice contents are not modelled yet, so the aliased-write gap is described as what task 4.5 brings. It adds `@memcpy` overlap, unchecked since task 3.6 (Claude's calls, task 3.13).

### D11. Benchmark

A generator in `bench/` writes a deterministic annotated file of at least 1000 lines from a fixed seed, built from templates of every construct family zct supports at that milestone, so the benchmark grows with the language. `zig build bench` builds zct with ReleaseFast, runs it on the generated file plus `examples/`, times each phase, and fails at one second or more.

- Zig 0.17 has no `std.time.Timer`, so times come from `std.Io.Clock.awake` (Claude's call, task 3.11).
- `bench/generate.zig` writes the file from a fixed seed with `std.Random.DefaultPrng`, in rounds of every template until it reaches 1000 lines: 1284 lines and 156 functions at M2. `zig build bench` rewrites `bench/generated.zig` in the source tree before timing it, and the file is committed, so a change to the generator shows in the diff and `zig build test` compiles the file with plain Zig like every file in `tests/` and `examples/` (Claude's calls).
- zct must find no error in the generated file, or the time would be that of reporting errors rather than proving, so the bench fails on any error in it. A seeded bug in each template, such as a removed guard or an off-by-one, was checked by hand to give errors, so the templates make zct prove something (Claude's calls).
- `bench/bench.zig` runs zct's own `cli.run` in its process, built with ReleaseFast, rather than timing a `zct` process, so that it can read the phases; the total leaves out process start. A ReleaseFast `zct check` of the same files took about 10ms of wall-clock time (Claude's call).
- Phases are exclusive: `src/timing.zig` keeps one current phase, and entering a phase moves the time to it until the function returns. `parse` covers `std.zig.Ast.parse` and the annotation scan, `translate` the translator's own work and the explanations, `check` `check.infer`, `normalize` `eval`, `apply` and `quote`, and `arith` the procedure; the rest is `other`. Without a clock, as in `zct` itself, entering a phase only compares a variable (Claude's calls). Lines for the ownership passes wait for them, in task 5.17.
- Gaps at M2: float literals such as `1.5` are unsupported constructs, so no template uses one; loops, data, pointers and allocators come with task 4.13, laws and ownership with task 5.17.
- Measured on klap1-mac on 2026-12-21: 0.007s warm and 0.027s on the first run, against the 1s budget; with `-Dbudget-ms=1` the step fails and prints the total and the budget.

### D12. Evaluator comparison

M5 ports an interaction-combinator evaluator, starting from whichever of abstract-algorithm, the Interaction Calculus or HVM4 needs the least code to read back terms, to Zig under `src/inet/`, with a header naming the source and commit. Core terms translate to nets (lambdas, applications and duplications as combinator nodes; built-in types encoded as λ-terms), reduce, and read back. A runner collects every core term the normalizer sees in `tests/` and `bench/`, runs both with a per-term time limit, and writes `docs/comparison.md`.

## Risks / Trade-offs

- [Translating Zig into the core is most of the work, more than the core itself] → Milestones add Zig constructs in order of how often agent bugs use them, and every unsupported construct is an error from the first day.
- [Fourier-Motzkin blows up on a real function] → Relevance filtering, the constraint limit, an error when it stops, and the bench per-phase timing to see it.
- [⚠️ The one-second budget is measured only on M2's subset, at 7ms; loops, laws and ownership are not measured] → `zig build bench` gates every milestone from M2 on; if a phase misses it, it is fixed before the milestone closes.
- [The `deinit` convention marks a type whose values may be dropped] → Arena allocations need no `deinit`; for anything else the leak error is usually right in Zig, and a `trusted` wrapper remains.
- [A general `Allocator` parameter that callers always pass an arena to gives leak errors] → Conservative by design, since the callee cannot know; pass the arena itself, or free.
- [Owned fields freed through a helper inside `deinit` are not seen as owned] → The field is then a borrow and the store errors, never passes; inline the free or use `trusted`.
- [The struct-borrow rule rejects valid code, such as a parser holding borrows from two buffers] → `trusted` in v1; revisit with real examples.
- [Unchecked and `trusted` callees are assumed to borrow, so a callee that frees hides a double free] → Counted as ownership gaps in the summary and listed in notes.
- [`std.zig.Ast` changes on Zig upgrades] → mise pins 0.17.1; an upgrade is its own change.
- [The checker and translation are not verified] → Stated in the README, as in Bend 2 where only the `--verdict` kernel is proven; `tests/cases/` and `examples/bugs/` are the evidence.

## Migration Plan

None. The repository is new; nothing depends on zct yet.

## Open Questions

These are left to the builder and change no spec or task:

- The exact core term encoding, within D4.
- The elimination order in D7, which decides which values a counterexample note shows.
- How ghost text is wrapped for `std.zig.Ast`.
- Diagnostic wording beyond the forms the diagnostics spec fixes, and the source file layout.

## Provisional names

Claude picked these names, and none is settled until Chris chooses it, the `//@` words included: approving how the syntax looks did not settle its words. Rename freely before archive; after archive a capability name becomes a directory under `openspec/specs/`.

- Project, repository and package: `zig-comment-types`; binary `zct`.
- The annotation marker `//@` and its eight words: `check`, `trusted`, `ensures`, `invariant`, `decreases`, `law`, `lemma`, `spec`.
- The built-in spec function `borrows`.
- Commands and flags: `zct check`, `zct laws`, `--expect-digest`, `--module`; build steps `zig build check` and `zig build bench`.
- The laws digest and its file `laws.digest`.
- Concepts: ghost code, spec function, lemma, resource, trust gap, ownership gap, the `deinit` convention.
- Change `add-zct-v1` and the capabilities `annotations`, `contracts`, `zig-subset`, `arithmetic`, `proofs`, `laws-digest`, `ownership`, `diagnostics`, `cli`, `check-speed`, `evaluator-comparison`.
- Paths: `tests/core/`, `tests/cases/`, `examples/bugs/`, `bench/`, `probes/`, `src/inet/`, `docs/comparison.md`, the files `src/source.zig`, `src/annotations.zig` and `tests/run_cases.zig`, the types `source.Message`, `annotations.Block` and `annotations.Text`, the `.zig.invalid` suffix, and the `// expect:` comment format.
- Inside the core, which users meet only in messages: the file `src/syntax.zig` and the printed syntax it reads, such as `switch (s, |x| M) { ... }` with its motive; every built-in name in `core.Builtin`, such as `refine`, `PtrConst` and `absurd`; the variant names `none`, `some`, `err` and `ok`; the multiplicity prefixes `0` and `1`, as in `(1 x: A) -> B`, `let 0 x = v; body` and `switch (1 s, |x| M)`; the type `Multiplicity`; the file `src/arith.zig` and its `Limits`, `Verdict`, `Unproven` and `Assignment`; the type `check.Unfilled` and its fields `hole` and `why`; the built-in `div` and the field names `low`, `high`, `floor` and `ceil` of its type; and the errors `NoSuchField`, `MultiplicityMismatch` and `GaveUp`.
- The translator: the file `src/translate.zig`, the field `annotations.Block.file_wide`, the function `source.sortByLocation`, the `unsupported construct:` wording, the obligation kinds `division by zero` and `negative dividend`, the built-ins `Float`, `fadd` and `fdiv`, and the case file `tests/cases/types.zig`.
- Task 3.6: the built-ins `fsub`, `fmul`, `floorDiv`, `divTrunc`, `divFloor`, `fit` with its variants `within` and `empty`, `shl`, `shr`, `slice` and `atArray`; the translator's `K.absurd` and `Op`; the obligation kinds `{T} overflow`, `{T} cast`, `shift amount`, `index out of bounds`, `slice start after end`, `@memcpy lengths`, `unreachable`, `assert` and `internal`; the wordings `this path is impossible` and `assignment to an element of`; and the case files `tests/cases/arithmetic.zig`, `indexing.zig`, `paths.zig` and `shift_amount.zig.invalid`.
- Task 3.7: the translator's `Contract`, `Ensures`, `Expr`, `Atom` and `Status`; the obligation kinds `precondition` and `postcondition`; the wording `call of '{name}', whose contract zct cannot translate`; the `ensures{i}` fields of a result's `Subset`; the erased `call` number of a callee's type; and the case file `tests/cases/contracts.zig`.
- Task 3.8: the translator's `Source` and `Statement`; the wordings `ghost code cannot assign the real variable`, `ghost code cannot assign`, `ghost code cannot write to`, `ghost code cannot return` and `a prong matches`; and the case files `tests/cases/ghost.zig` and `ghost_name.zig.invalid`.
- Task 3.9: the file `src/explain.zig` and its `Names`; the translator's `Summary`; `check.Unfilled.gave_up` and `arith.relatedFacts`; the wordings `known facts:`, `no known facts share a variable with the claim`, `the facts allow`, `to fix:` and its hints, `precondition of '{name}' declared here`, `the value of an 'if' or 'switch'`, `the arithmetic procedure gave up`, `unsupported construct: call to '{name}'`, `to call it from checked code, wrap it in a '//@ trusted' function with a contract` and `'{name}' is trusted: zct does not check its body`; the summary wording `zct: N functions checked, M trusted`; and the case files `tests/cases/diagnostics.zig` and `summary.zig`.
- Task 3.10: the `_fixed.zig` suffix of a fixed twin, and the example files `average`, `share` and `payload`.
- Task 3.11: the file `src/timing.zig`, its `Phase` and the phase names `other`, `parse`, `translate`, `check`, `normalize` and `arith`; the files `bench/generate.zig`, `bench/bench.zig` and `bench/generated.zig`; the option `-Dbudget-ms`; the generated file's function and type names, such as `boundedAdd` and `Shade`; and the bench's output wording, such as `bench: X.XXXs total, budget Y.YYYs`, its phase labels and `at or over the ... budget`.
- Task 3.12: the path `examples/consumer/`, its package name `consumer` and its function `middle`.
- The `assert` notes fix found in task 3.13: `arith.denial` and `check.Unfilled.scope`.
- Task 3.13: the case file `tests/cases/readme.zig` and its functions `pivot` and `pivotOf`, and the test file `tests/readme.zig` with its module name `readme`.
- Task 4.1: the case file `tests/cases/loops.zig` and its function names; the translator's `Loop`, `Via`, `Back`, `Input`, `Invariant`, `K.iteration`, `Frame.back`, `Obligation.via` and `Obligation.names`; the `rec` name `loop` for an unlabeled loop and the counter names `n`, `n2` and on; the obligation kinds `loop invariant`, `loop measure`, `unequal lengths` and `range start after end`, and the claim wording `{e} decreases`; the notes `when the loop starts here`, `after an iteration that ends here`, `after an iteration that continues here` and the hint `state a loop invariant`; the wordings `ghost code cannot break` and `ghost code cannot continue`; and the unsupported-construct wordings `'{word}' loop in ghost code`, `'inline' loop`, `capture of a 'while' loop`, `pointer capture`, `'for' over '{type}'`, `'for' loop over unbounded ranges only`, `a second 'decreases'` and `'{word}' with a value`.
- Task 4.2: the file `src/totality.zig` and its `Function`, `Call` and `Classification`; `annotations.Status`, `annotations.status` and `annotations.fileWide`; the translator's `Obligation.origin_kind`; the obligation kind `recursion measure`; the note `measure of '{name}' declared here`; the wordings `cannot prove the recursion ends: zct does not check '{name}'` and `cannot prove the recursion ends: '{name}' has no 'decreases'`; the unsupported-construct wording `'decreases' of a float`; the case file `tests/cases/recursion.zig` and its function names; and the test file `tests/totality.zig`.
- Task 4.5: the case file `tests/cases/memory.zig` and its function and type names, such as `Box`, `PairBox` and `ConstBox`; the built-ins `load` and `addr`, and `at`'s new argument `m`; the memory local's name `(memory)` and the ` (earlier)` mark in notes; the translator's `Type.pointer`, `Local.memory`, `Local.address`, `MemoryPlace`, `Address`, `fresh`, `writes`, `addresses`, `joining`, `pointee`, `memoryOf`, `newVersion`, `written`, `memoryWrite`, `operationOn`, `memoryIn`, `leaveJoin`, `forget`, `localWritten` and `afterJoin`; explain's `Names.stamps`, `newest` and `memoryRead`; and the unsupported-construct wordings `'&' of '{text}', which is not a local`, `'&' other than for a pointer argument of a call`, `'&{name}' inside an expression that branches`, `assignment through '{type}'` and `'{type}' where '{type}' is expected`.
- Task 4.4: the case file `tests/cases/data.zig` and its function and type names; the translator's `Type.structure`, `Type.tagged_union`, `Struct`, `Union`, `Member`, `Value.variant`, `Local.narrowed`, `Narrowed`, `Place`, `Narrowing`, `VariantTest`, `Comparison.variant` and `prongFor`; the obligation kind `inactive union field` and the claim wording `{u} == .{variant}`; and the unsupported-construct wordings `field '{name}' of '{type}'`, `assignment to a field of '{type}'`, `'{type}' literal without exactly one field`, `'{type}' literal without field '{name}'`, `second value of field '{name}'`, `'.{name}' without a payload`, `capture on 'else'` and `tag capture`.
- Task 4.6: the case file `tests/cases/generics.zig` and its function names, such as `widen`, `ignore`, `spell` and `grow`; the translator's `TypeBinding`, `Instance`, `Site`, `Arguments`, `max_instances`, `instantiate`, `instantiated`, `instance`, `uncalled`, `generic`, `binding`, `bindingsText` and `typeText`; `Summary.notes`; the note `when '{name}' is called here with {bindings}` and the summary note `'{name}' is unchecked: no checked code calls this generic function`; and the unsupported-construct wordings `call of '{name}', which has a '{word}' parameter`, `call of '{name}' with an address for its 'anytype' parameter '{name}'`, `call of '{name}', whose parameter '{name}' has type '{type}'`, `call of '{name}', whose return type is '{type}'`, `call of '{name}' with other types on another path` and `call of '{name}', which would make more than {n} instances of it`.
- Task 4.7: the file `src/std_table.zig`, the case file `tests/cases/std_library.zig` and its function names; the core built-ins `min` and `max`, and the field names `left`, `right` and `either` and the variant names `left` and `right` of their type; the translator's `Table`, `Promised`, `Value.promised`, `Site.table`, `Local.known`, `stdFunction`, `alias`, `dottedNames`, `declType`, `evaluated`, `constantIn`, `extremum`, `extremumOf`, `extremumBounds`, `comptimeKnown`, `fittingRange` and `knownBoth`; and the unsupported-construct wordings `operand of '{name}' that zct cannot tell is known at compile time or not`, `'{name}' on '{type}'` and `'{name}' whose result type is wider than 64 bits or 'u0'`.
- Task 4.7, second part: the case file `tests/cases/allocators.zig` and its function names; the translator's `Site.method`, `Method`, `methodDecl`, `receiverArgument`, `addressOfLocal`, `tableConstant`, `tableStruct`, `tableType`, `tableGeneric`, `stdPath`, `stdCallee`, `aliasedType`, `inTable`, `isType`, `Table.declaration` and `Table.member`.
- Task 4.8: the case file `tests/cases/unchecked.zig` and its function names; `Summary.unchecked_calls`, the translator's `File.unchecked`, `uncheckedCallees`, `Translation.unreadable`, `returnTypeError` and `comptimeType`; the summary wording `{n} unchecked calls` and the note `'{name}' is unchecked: zct assumes only its signature where checked code calls it`; and the unsupported-construct wording `call of '{name}', whose return type '{type}' needs comptime evaluation`.
