# Annotations

## Purpose

Defines how people write specs for Zig code: `//@` comments in Zig syntax, where each block applies, what ghost code is, and which functions zct checks.

## ADDED Requirements

### Requirement: Annotations never change what Zig builds
Every annotation SHALL be a `//@` line comment, so the Zig compiler ignores it. zct SHALL accept `//@` lines anywhere `zig fmt` leaves them, including between `///` doc comments and `fn`, and inside function bodies.

#### Scenario: Annotated file compiles unchanged
- **WHEN** a Zig file in `tests/` or `examples/` carries `//@` annotations
- **THEN** `zig test` on that file compiles and runs as it does with every `//@` line removed

#### Scenario: zig fmt keeps annotations in place
- **WHEN** `zig fmt --check` runs on an annotated file
- **THEN** it reports no change, and each `//@` line stays before the token it annotates

### Requirement: Nine annotation words
A `//@` block SHALL start with one of nine words, `check`, `trusted`, `ensures`, `invariant`, `decreases`, `law`, `lemma`, `spec` or `ignore`, or else SHALL be ghost code. The text after a word, and ghost code, SHALL be parsed as Zig, except that `ignore` takes the name of a rule and a Zig string literal.

#### Scenario: Word followed by a Zig expression
- **WHEN** a function is preceded by `//@ ensures |r| r <= xs.len`
- **THEN** zct reads `r <= xs.len` as a Zig expression and `r` as the name of the return value

#### Scenario: Malformed annotation
- **WHEN** a `//@ ensures` line holds text that does not parse as a Zig expression
- **THEN** zct reports an error at that line and checks nothing that depends on it

#### Scenario: Function named like a word
- **WHEN** ghost code calls a function named `check` as `@"check"(x)`
- **THEN** zct reads it as a ghost call, not as the `check` annotation

### Requirement: An ignore comment gives its reason
`ignore` SHALL be followed by the rule it ignores, of which `borrow` is the only one, and by a string that says why. A missing rule, an unknown rule, a missing reason, or a reason with nothing but spaces SHALL be an error, and such a comment SHALL hide nothing.

#### Scenario: No reason
- **WHEN** a statement with a borrow conflict comes after `//@ ignore borrow`
- **THEN** zct reports an error at the comment that asks for a reason, and reports the conflict too

#### Scenario: Empty reason
- **WHEN** a comment reads `//@ ignore borrow ""`
- **THEN** zct reports the same error as for a missing reason

#### Scenario: Unknown rule
- **WHEN** a comment reads `//@ ignore overflow "it fits"`
- **THEN** zct reports an error that names `borrow` as the only rule that can be ignored

### Requirement: A block attaches to the next token
A block of consecutive `//@` lines SHALL apply to the first Zig token after it. `check` SHALL be accepted at the top of a file; `check`, `ensures`, `decreases`, `trusted`, `law`, `lemma` and `spec` before `fn`, in any order with `///` doc comments; `invariant` and `decreases` before `while` or `for`; and `ignore` and ghost code where a statement may go.

#### Scenario: Block before a function
- **WHEN** an `ensures` line sits between a `///` doc comment and `fn`
- **THEN** it applies to that function

#### Scenario: Word in the wrong place
- **WHEN** an `invariant` line comes before a `fn` instead of a loop
- **THEN** zct reports an error at that line

### Requirement: Ghost code
`//@` text that does not start with one of the nine words SHALL be ghost code: Zig statements that zct checks and the Zig compiler never sees. Ghost code MAY read real variables, MUST NOT assign them, write to memory or return, and real code SHALL NOT see ghost names. Consecutive ghost lines SHALL form one block, so a ghost `if` may span several lines.

#### Scenario: Ghost assert
- **WHEN** a function body holds `//@ assert(i < xs.len);`
- **THEN** zct proves `i < xs.len` at that point and uses it as a fact afterwards

#### Scenario: Ghost code assigns a real variable
- **WHEN** a ghost line assigns a variable declared in real code
- **THEN** zct reports an error at that line

#### Scenario: Real code uses a ghost name
- **WHEN** real code refers to a name declared only in ghost code
- **THEN** zct reports an error, as the Zig compiler would

### Requirement: Values named by captures
A value a spec needs to name SHALL be captured the way Zig captures values: `ensures |r|` names the return value, and `invariant |n|` names the number of iterations done so far. Both captures SHALL be optional.

#### Scenario: Iteration count without a Zig capture
- **WHEN** a `for` loop is preceded by `//@ invariant |n| total <= n * 255`
- **THEN** zct checks the invariant with `n` as the iteration count, and the loop needs no index capture that only the spec uses

### Requirement: Which functions are checked
A function SHALL be checked when its file starts with `//@ check`, or when any annotation other than `trusted` comes before it. Every other function SHALL be unchecked.

#### Scenario: File-wide check
- **WHEN** a file starts with `//@ check`
- **THEN** zct checks every function in that file

#### Scenario: One annotated function
- **WHEN** a file without `//@ check` has one function preceded by `//@ ensures`
- **THEN** zct checks that function and no other function in the file

### Requirement: Default contract
A checked function with no leading asserts and no `ensures` SHALL get the default contract: every operation in it MUST be safe for all inputs of its Zig parameter types.

#### Scenario: Unannotated overflow in a checked file
- **WHEN** `fn average(a: u32, b: u32) u32 { return (a + b) / 2; }` is in a file that starts with `//@ check`
- **THEN** zct reports that it cannot prove `a + b <= 4294967295`
