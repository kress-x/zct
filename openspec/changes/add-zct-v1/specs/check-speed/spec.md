# Check speed

## Purpose

Keeps checking fast, which Chris made a condition of accepting a symbolic checker: a benchmark step fails the build when checking takes one second or more.

## ADDED Requirements

### Requirement: Benchmark input
`bench/` SHALL hold a generated annotated Zig file of at least 1000 lines that uses every supported construct family, laws and ownership included, and `zig build bench` SHALL check it together with every file in `examples/`.

#### Scenario: Generated file covers the language
- **WHEN** the benchmark file is regenerated
- **THEN** it has at least 1000 lines and contains loops with invariants, laws with proof steps, allocations with `defer`, and borrows

### Requirement: One-second budget
`zig build bench` SHALL build zct with ReleaseFast, run it on the benchmark input, and fail when the whole run takes one second or more on klap1-mac.

#### Scenario: Within budget
- **WHEN** `zig build bench` runs on klap1-mac and checking takes 0.4 seconds
- **THEN** the step succeeds and prints the total time

#### Scenario: Over budget
- **WHEN** a change makes checking the benchmark take 1.2 seconds on klap1-mac
- **THEN** `zig build bench` fails and prints the total time and the budget

### Requirement: Time per phase
`zig build bench` SHALL print the time spent in each phase, at least parsing, translation, normalization, the arithmetic procedure and the ownership passes, so a slow phase is named.

#### Scenario: Slow phase named
- **WHEN** `zig build bench` runs
- **THEN** it prints one line per phase with its time and share of the total

### Requirement: Milestones keep the budget
From the milestone that first checks Zig code onwards, no milestone SHALL be complete while `zig build bench` fails.

#### Scenario: Milestone gate
- **WHEN** a milestone's tasks are done but `zig build bench` exceeds the budget
- **THEN** the milestone stays open until the time is back under one second
