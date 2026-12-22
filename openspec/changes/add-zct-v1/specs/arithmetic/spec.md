# Arithmetic

## Purpose

Defines how arithmetic in specs is read, and what zct guarantees when it decides whether the facts in scope prove an obligation.

## ADDED Requirements

### Requirement: Exact arithmetic in specs
Arithmetic in `//@` text and in the bodies of laws and lemmas SHALL be exact, as with `comptime_int`, and SHALL create no overflow obligation. Arithmetic in real code, real `assert` calls included, SHALL follow Zig's types and create the usual obligations.

#### Scenario: Spec product cannot overflow
- **WHEN** an `ensures` line states `r <= xs.len * 255`
- **THEN** zct creates no overflow obligation for `xs.len * 255`

#### Scenario: Real assert keeps Zig arithmetic
- **WHEN** a real `assert(a + b > c)` adds two `u32` values outside the precondition
- **THEN** zct creates the obligation that `a + b` fits in `u32`

### Requirement: Sound decision for linear integer arithmetic
zct SHALL decide obligations over linear integer arithmetic, treating any non-linear subterm, such as `a * b` or a call that does not unfold, as an opaque atom. It MUST NOT report an obligation as proven unless it follows from the facts in scope.

#### Scenario: Linear fact chain
- **WHEN** the facts are `i < j` and `j <= xs.len` and the obligation is `i < xs.len`
- **THEN** zct proves it

#### Scenario: Non-linear term as an atom
- **WHEN** the facts include `a * b <= 100` and the obligation is `a * b + 1 <= 101`
- **THEN** zct proves it, treating `a * b` as one atom

### Requirement: Equal arguments give equal results
zct SHALL treat two reads of a slice or array, or two calls of a function that changes nothing, as the same value when the facts make their arguments equal and no memory they read was written between them.

#### Scenario: Equal indexes
- **WHEN** the facts are `xs[0] == 7` and `i == 0` and the obligation is `xs[i] == 7`
- **THEN** zct proves it

#### Scenario: Element of a part of a slice
- **WHEN** the obligation is `xs[1..][i - 1] == xs[i]`
- **THEN** zct proves it

### Requirement: Giving up is an error
When the procedure stops at its size limit, the obligation SHALL be reported as an error saying the arithmetic procedure gave up, never as a pass.

#### Scenario: Too many related facts
- **WHEN** an obligation shares variables with more facts than the size limit allows
- **THEN** zct reports an error at the operation, saying the arithmetic procedure gave up

### Requirement: Only related facts are used
The procedure SHALL receive only the facts that share a variable with the obligation, directly or through other facts, so unrelated facts in scope do not slow it down or make it give up. An obligation with no variables, such as a path that must be impossible, SHALL be tried against each group of facts that share variables, directly or through other facts, one group at a time.

#### Scenario: Unrelated facts in a long function
- **WHEN** a function has many facts about variables that never meet the variables of an obligation
- **THEN** zct proves or rejects that obligation exactly as it would without those facts

#### Scenario: Impossible path
- **WHEN** `unreachable` stands on a path whose facts contradict each other, and the function has many facts about other variables
- **THEN** zct proves the path impossible exactly as it would without those other facts

### Requirement: Disjunctions split into cases
Facts and goals that are disjunctions SHALL be split into cases up to a fixed limit. Past the limit, the obligation SHALL be reported as an error saying the procedure gave up.

#### Scenario: Two-case fact
- **WHEN** the facts include `x == 0 or x >= 2` and `x != 0`, and the obligation is `x >= 2`
- **THEN** zct proves it by cases

#### Scenario: Many tests that do not matter
- **WHEN** a path has passed the tests `a != 1` to `a != 12`, and an obligation follows from the range of `a` alone
- **THEN** zct proves it
