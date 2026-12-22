# Proofs

## Purpose

Defines laws, lemmas and spec functions, and how people and agents prove laws with ordinary Zig code: unfolding, proof steps, cases and induction.

## ADDED Requirements

### Requirement: Laws
A function marked `//@ law` SHALL return `void` and hold only `const` declarations, `assert` calls and ghost code. Its leading asserts SHALL be its hypotheses and its other asserts its claims. zct SHALL prove every claim for all arguments that satisfy the hypotheses.

#### Scenario: Law that holds
- **WHEN** a law assumes `xs.len > 0` and claims `get(xs, 0) == xs[0]`
- **THEN** zct reports it proven and counts it in the summary

#### Scenario: Broken law
- **WHEN** a law claims `count(xs, v) < xs.len` with no hypothesis
- **THEN** zct reports an error at that claim

#### Scenario: Law with a real statement
- **WHEN** a function marked `//@ law` contains a `var` declaration or an assignment
- **THEN** zct reports an error at that statement

### Requirement: Where hypotheses end
A law's hypotheses SHALL end before its first assert that calls a function other than a spec function or one of the standard library, before its first `const` declaration or ghost code, and before its last assert when nothing else would be a claim.

#### Scenario: Assert that calls code
- **WHEN** a law holds only `assert(xs.len > 0);` and `assert(get(xs, 0) == xs[0]);`
- **THEN** the first is a hypothesis and the second a claim

#### Scenario: Only comparisons
- **WHEN** a law holds only `assert(x < 10);` and `assert(x < 20);`
- **THEN** the first is a hypothesis and the second a claim

#### Scenario: Ghost assert first
- **WHEN** a law starts with `//@ assert(x < 10);`
- **THEN** zct must prove that step, and the asserts after it are claims

### Requirement: Laws run as tests
A law SHALL remain an ordinary Zig function, so a `test` block can call it on sample inputs and `zig build test` runs it with Zig's own arithmetic.

#### Scenario: Law called from a test
- **WHEN** a `test` block calls a law with sample arguments
- **THEN** `zig test` compiles and runs it, and a false claim on those arguments panics at its assert

### Requirement: Unfolding total callees in claims
Inside a law, a lemma or a spec, each call to a total checked function SHALL unfold one level, split on its branches. A function SHALL be total when every loop has a `decreases` measure or is a `for` loop over a range or slice, and every recursive call has a `decreases` measure. Partial functions SHALL still be checked for every obligation but SHALL NOT unfold. A total function that changes nothing SHALL also unfold in the conditions and ghost code of ordinary code.

#### Scenario: Claim proven by unfolding
- **WHEN** a law claims `get(xs, 0) == xs[0]` and `get` returns `xs[i]`
- **THEN** zct proves the claim with no proof steps

#### Scenario: Partial callee stays opaque
- **WHEN** a law's claim depends on the body of a `while` loop function with no `decreases`
- **THEN** zct does not unfold it and reports that it cannot prove the claim

### Requirement: Proof steps are ghost code
Proof steps SHALL be ghost code in the law's body: `//@ assert(P);` for an intermediate step, a ghost call to another law or lemma to use its claims, and ghost `if` and `switch` to split into cases. zct SHALL check each step and use it as a fact afterwards.

#### Scenario: Using another law
- **WHEN** a law needs a fact that another law claims, and its body holds a ghost call to that law with suitable arguments
- **THEN** zct proves the called law's hypotheses there and adds its claims as facts

#### Scenario: Case split
- **WHEN** a ghost `if (xs.len == 0)` splits a proof in two
- **THEN** zct proves the remaining claims on each branch with that branch's condition as a fact

### Requirement: Induction through recursive ghost calls
A law with `//@ decreases e` SHALL be able to call itself in ghost code on arguments where `e` is smaller, and zct SHALL use that call's claims as the induction hypothesis.

#### Scenario: Induction over a slice
- **WHEN** law `countTwo` under `//@ decreases xs.len` holds `//@ if (xs.len > 0) countTwo(xs[1..], v, w);` and claims `count(xs, v) + count(xs, w) <= xs.len`
- **THEN** zct proves the claim

#### Scenario: Recursive call that does not decrease
- **WHEN** a law calls itself in ghost code on the same arguments
- **THEN** zct reports an error at that call

### Requirement: Lemmas
A function marked `//@ lemma` SHALL be checked as a law is, and SHALL be left out of the laws digest.

#### Scenario: Agent adds a lemma
- **WHEN** an agent adds a proven lemma in a non-law file
- **THEN** the laws digest stays the same

### Requirement: Spec functions
A function marked `//@ spec` SHALL be an ordinary Zig function for use in specs. It MUST be total and MUST NOT have side effects. It SHALL unfold wherever a spec calls it.

#### Scenario: Spec function in a precondition
- **WHEN** a function's ghost precondition calls a spec function `isSorted(xs)`, and a law's claim depends on that precondition
- **THEN** zct unfolds `isSorted` one level in proofs that need it

#### Scenario: Spec function with a side effect
- **WHEN** a function marked `//@ spec` assigns a global variable
- **THEN** zct reports an error at the assignment

### Requirement: The core rejects paradoxes
The core that zct checks laws in SHALL be predicative, so no law is provable through a type-in-type paradox.

#### Scenario: Core test for a paradox
- **WHEN** a core test builds a term that needs a type to contain itself, as Girard's paradox does
- **THEN** the core rejects it
