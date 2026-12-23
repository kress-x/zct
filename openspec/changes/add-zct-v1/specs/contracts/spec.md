# Contracts

## Purpose

Defines the claims zct proves about checked Zig functions: preconditions, postconditions, loop invariants and measures, trusted functions, and the safety obligation each Zig operation creates.

## ADDED Requirements

### Requirement: Leading asserts are the precondition
The `assert` calls at the start of a checked function's body, before any other statement, SHALL be its precondition, together with ghost `//@ assert(P);` lines among them. `assert` SHALL mean `std.debug.assert` under any name that resolves to it. The body SHALL assume the precondition.

#### Scenario: Precondition used inside the body
- **WHEN** `fn get(xs: []const u8, i: usize) u8` starts with `assert(i < xs.len);` and then returns `xs[i]`
- **THEN** zct proves the indexing safe from the precondition

#### Scenario: Assert after another statement
- **WHEN** an `assert` follows a `const` declaration in the body
- **THEN** zct treats it as a claim to prove, not as part of the precondition

#### Scenario: Ghost precondition
- **WHEN** a function starts with `//@ assert(isSorted(xs));` before any other statement
- **THEN** zct adds it to the precondition, and the compiled program never evaluates it

### Requirement: Callers prove the precondition
At every call to a checked function that zct sees in checked code, zct SHALL prove the callee's precondition with the arguments substituted.

#### Scenario: Call that breaks a precondition
- **WHEN** checked code calls `get(xs, xs.len)`
- **THEN** zct reports at the call that it cannot prove `xs.len < xs.len`

### Requirement: Postconditions
`//@ ensures |r| P` before a function SHALL state that `P` holds for its return value `r` on every return. Several `ensures` lines SHALL all hold. For an `E!T` return type, `r` SHALL be the success value, and for `?T` or `E!?T` the payload, so `P` says nothing about a `null`. Callers SHALL get `P` as a fact after the call. Two calls SHALL be two values, unless the arguments are equal and the function's result depends on them and on memory that nothing wrote in between alone.

#### Scenario: Return that breaks the postcondition
- **WHEN** a function with `//@ ensures |r| r <= xs.len` returns `xs.len + 1` on some path
- **THEN** zct reports an error at that `return`

#### Scenario: Caller uses the postcondition
- **WHEN** checked code sets `const n = count(xs, v);`, proves `n > 0` and indexes `xs[n - 1]`, and `count` ensures `r <= xs.len`
- **THEN** zct proves the index in bounds

#### Scenario: Postcondition of an optional
- **WHEN** `find` has `//@ ensures |i| i < xs.len` and returns `?usize`, and checked code reads `xs[i]` in `if (find(xs)) |i|`
- **THEN** zct proves the index in bounds, and `return null` in `find` claims nothing

#### Scenario: Two calls are two values
- **WHEN** checked code calls `f(xs)` twice, writes `xs[0]` between the calls, and asserts that the results are equal
- **THEN** zct reports an error at the assert

### Requirement: Comptime asserts are facts
A `comptime assert(c)` SHALL be taken as a fact, because the Zig compiler proves it.

#### Scenario: Comptime assert on a constant
- **WHEN** a checked function contains `comptime assert(N > 0);` and later divides by `N`
- **THEN** zct proves the divisor nonzero

### Requirement: Loop invariants
`//@ invariant |n| P` before a `while` or `for` loop SHALL state that `P` holds each time the loop head is reached, where `n` counts the iterations done so far. zct SHALL prove `P` on entry, with `n` equal to 0, and after each iteration, and SHALL assume it at the loop head. When a `for` loop runs to the end, `n` SHALL equal the number of items it iterates over.

#### Scenario: Invariant proves a sum fits
- **WHEN** `sum` adds `u8` items into a `u32` under `//@ invariant |n| total <= n * 255`, with the precondition `xs.len <= std.math.maxInt(u32) / 255`
- **THEN** zct proves every `total += x` fits in `u32`

#### Scenario: Invariant broken by the body
- **WHEN** a loop body makes its invariant false
- **THEN** zct reports an error at the invariant line, with a note naming the end of the body

### Requirement: Termination measures
`//@ decreases e` before a loop or a recursive function SHALL state an integer measure. zct SHALL prove that `e >= 0` and that `e` is strictly smaller after each iteration or at each recursive call.

#### Scenario: Measure that does not decrease
- **WHEN** a `while` loop under `//@ decreases hi - lo` has a path that leaves `lo` and `hi` unchanged
- **THEN** zct reports an error at the `decreases` line

### Requirement: Trusted functions
`//@ trusted` before a function SHALL make zct assume its contract and skip its body. The summary SHALL list every trusted function by name. A function without a body, such as an `extern fn`, SHALL be unchecked unless it is `trusted`, and an annotation other than `trusted` on it alone SHALL be an error.

#### Scenario: Trusted wrapper
- **WHEN** a `trusted` function with an `ensures` line wraps a call zct cannot translate
- **THEN** checked callers get its `ensures` as a fact, and the summary names the function

### Requirement: Arithmetic operator obligations
Each `+`, `-`, `*`, unary `-`, and compound assignment such as `+=` in checked code SHALL create the obligation that its result fits its type. `+%`, `-%`, `*%` and `@truncate` SHALL create no obligation and SHALL be modelled as exact modular arithmetic.

#### Scenario: Overflow on addition
- **WHEN** a checked function returns `(a + b) / 2` for `a: u32, b: u32` with no precondition
- **THEN** zct reports `cannot prove a + b <= 4294967295 (u32 overflow)` at the `+`

#### Scenario: Wrapping addition
- **WHEN** a checked function computes `a +% b`
- **THEN** zct reports no obligation for it

### Requirement: Division and shift obligations
`/`, `%`, `@divTrunc`, `@divFloor`, `@mod` and `@rem` SHALL create the obligation that the divisor is not 0, and on signed operands that the operation is not the minimum value divided by -1. That holds for `@rem` and `@mod` too: their result would be 0, but a debug build on x86-64 stops there. `a << b` and `a >> b` SHALL create the obligation that `b` is less than the bit width of `a`'s type.

#### Scenario: Division by a parameter
- **WHEN** a checked function divides by a parameter `d` that nothing bounds away from 0
- **THEN** zct reports that it cannot prove `d != 0`

#### Scenario: Signed division overflow
- **WHEN** a checked function computes `@divTrunc(a, b)` for `a: i32, b: i32` with only `b != 0` known
- **THEN** zct reports that it cannot rule out `a == -2147483648` with `b == -1`

#### Scenario: Signed remainder of the minimum
- **WHEN** a checked function computes `@rem(a, b)` for `a: i32, b: i32` with only `b != 0` known
- **THEN** zct reports that it cannot rule out `a == -2147483648` with `b == -1`

### Requirement: Cast obligations
`@intCast(x)` SHALL create the obligation that `x` fits the target type.

#### Scenario: Narrowing cast
- **WHEN** a checked function casts a `usize` parameter to `u8` with `@intCast` and no bound on it
- **THEN** zct reports that it cannot prove the value is at most 255

### Requirement: Indexing and slicing obligations
`xs[i]` SHALL create the obligation `i < xs.len`. `xs[a..b]` SHALL create `a <= b` and `b <= xs.len`, and `xs[a..]` SHALL create `a <= xs.len`. `@memcpy(dst, src)` SHALL create `dst.len == src.len`.

#### Scenario: Off-by-one loop bound
- **WHEN** a checked `while (i <= xs.len)` loop reads `xs[i]`
- **THEN** zct reports that it cannot prove `i < xs.len` at the indexing

#### Scenario: Slice past the end
- **WHEN** a checked function slices `xs[1..]` with no fact that `xs.len >= 1`
- **THEN** zct reports that it cannot prove `1 <= xs.len`

### Requirement: Optional unwrap and unreachable obligations
`opt.?` SHALL create the obligation that `opt` is not null. `unreachable`, `@panic` and `std.debug.panic` SHALL create the obligation that their path is impossible. A call of any other function that returns `noreturn` SHALL end its path without one.

#### Scenario: Code after a call that never returns
- **WHEN** a checked function calls `std.process.exit(1)` if `i >= xs.len`, and then reads `xs[i]`
- **THEN** zct proves the index in bounds

#### Scenario: Unchecked unwrap
- **WHEN** a checked function unwraps the result of `std.mem.indexOfScalar` with `.?` without testing it
- **THEN** zct reports that it cannot prove the optional is not null

#### Scenario: Reachable unreachable
- **WHEN** a `switch` prong that the facts allow ends in `unreachable`
- **THEN** zct reports an error at `unreachable`

### Requirement: Assert obligations
An `assert(c)` outside the precondition SHALL create the obligation `c`, and zct SHALL take `c` as a fact after it.

#### Scenario: Assert that can fail
- **WHEN** a checked function asserts `x > 0` after setting `x` to a value the facts allow to be 0
- **THEN** zct reports an error at that assert

### Requirement: Facts in scope
At each point, zct SHALL assume: the precondition; the range of every integer-typed value; `xs.len >= 0`; the condition of an `if` or `while` on its true path and its negation on the other; the value a `switch` prong matched; `i < xs.len` and `x == xs[i]` inside `for (xs, 0..) |x, i|`; the payload of `if (opt) |v|`; an `assert` after it; a callee's `ensures` after the call; and the loop invariant at the loop head.

#### Scenario: Branch condition as a fact
- **WHEN** a checked function reads `xs[i]` inside `if (i < xs.len)`
- **THEN** zct proves the index in bounds without a precondition
