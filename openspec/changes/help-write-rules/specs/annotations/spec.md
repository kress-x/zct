# Spec Delta

## ADDED Requirements

### Requirement: Compile log in ghost code
`//@ @compileLog(<values>);` where a statement may go SHALL make zct print, for each value, a note with its source and the facts at that place that share a variable with it, and its value when only one is possible. It SHALL say so when no run reaches the place. It SHALL accept any number of values, of any type zct reads; without values it says only whether the place is reached.

#### Scenario: Index after a test
- **WHEN** `//@ @compileLog(i);` stands after `if (i >= xs.len) return 0;`
- **THEN** a note says that `i < xs.len`

#### Scenario: Place that no run reaches
- **WHEN** the log stands under two tests that contradict each other
- **THEN** the note says that no run reaches it

#### Scenario: Several paths
- **WHEN** the log stands after an `if` whose two paths know different things
- **THEN** zct prints what it knows on each path, and the same knowledge once

#### Scenario: Slice
- **WHEN** a value in the log is a slice
- **THEN** the note tells what zct knows about its length

#### Scenario: Only value
- **WHEN** the tests before the log leave `a` only the value 4, or show that `o` is null
- **THEN** the note says that `a` is 4, or that `o` is null

### Requirement: A compile log tells what holds now
Each fact in a compile log SHALL hold when a run gets there, for the values that its names have then. A name or a place in memory that has changed since the fact was learned SHALL read with ` (earlier)`. An index or other operation inside the log SHALL NOT count as a fact. An operation that zct cannot read prints as its source, with the values it had when it ran.

#### Scenario: Value that has changed
- **WHEN** the log of `down` stands after `down -= 1`
- **THEN** the note says that `down == down (earlier) - 1`

#### Scenario: Index in the log
- **WHEN** the log holds `xs[i]`, and no test before it bounds `i`
- **THEN** no note says that `i < xs.len`

### Requirement: A compile log fails the run
As in Zig, a compile log SHALL be an error, `found compile log statement`, so that a run with one never passes. It SHALL NOT change what zct proves.

#### Scenario: Log left in
- **WHEN** a file without other errors holds a compile log
- **THEN** zct reports it and exits with status 1

#### Scenario: Code that zct does not check
- **WHEN** the log stands in a function that zct does not check, such as a generic one that no checked code calls
- **THEN** zct reports the log and says that it did not check the code

#### Scenario: Before the precondition
- **WHEN** the log stands before or between the `assert` calls at the start of a function
- **THEN** they are still its precondition

#### Scenario: Other errors
- **WHEN** a file with two errors gets a compile log
- **THEN** zct still reports the same two errors
