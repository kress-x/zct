# Evaluator comparison

## Purpose

Keeps Chris's condition for accepting the checker's own normalizer: an interaction-combinator evaluator ported to Zig is compared with it on every core term the tests and benchmark produce, before v1 is done.

## ADDED Requirements

### Requirement: Interaction-combinator evaluator in Zig
The repository SHALL contain an interaction-combinator evaluator written in Zig, ported or adapted from abstract-algorithm, the Interaction Calculus or HVM4, that translates core terms to interaction nets, reduces them, and reads the result back as a core term. Ported files SHALL keep a comment naming their source.

#### Scenario: Round trip on a closed term
- **WHEN** the evaluator normalizes a closed core term such as a Church-numeral addition
- **THEN** it reads back the same normal form the normalizer produces

#### Scenario: Ported file names its source
- **WHEN** a file contains code ported from one of the source projects
- **THEN** its header comment names the project and the commit it came from

### Requirement: Every test and bench term is compared
A comparison run SHALL normalize every core term that `tests/` and `bench/` produce with both evaluators, recording for each term whether the results match, whether either evaluator failed, hung past a time limit or produced a wrong normal form, and the time each took.

#### Scenario: Comparison run
- **WHEN** the comparison step runs
- **THEN** it records one result per term for both evaluators and exits with status 0 even when they differ

#### Scenario: Evaluator hangs
- **WHEN** the interaction-net evaluator does not finish a term within the time limit
- **THEN** the run records a timeout for that term and continues with the next

### Requirement: Comparison report
`docs/comparison.md` SHALL report the terms where the results differ or one evaluator fails, the total time of each evaluator and its ten slowest terms, and a conclusion on whether the checker switches evaluators. v1 SHALL NOT be complete without it.

#### Scenario: Report exists before v1
- **WHEN** v1 is reviewed for completion
- **THEN** `docs/comparison.md` exists and was generated from a comparison run on the final tests and bench

### Requirement: Switching needs a clean gain
The checker SHALL switch to the interaction-net evaluator only when the report shows it faster on the benchmark with no wrong result and no failure on any term the normalizer handles.

#### Scenario: Faster but wrong on one term
- **WHEN** the report shows the interaction-net evaluator faster overall but with a wrong normal form on one term
- **THEN** the checker keeps its normalizer
