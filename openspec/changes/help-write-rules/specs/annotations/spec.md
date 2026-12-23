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

### Requirement: A compile log fails the run
As in Zig, a compile log SHALL be an error, `found compile log statement`, so that a run with one never passes. It SHALL NOT change what zct proves.

#### Scenario: Log left in
- **WHEN** a file without other errors holds a compile log
- **THEN** zct reports it and exits with status 1

#### Scenario: Other errors
- **WHEN** a file with two errors gets a compile log
- **THEN** zct still reports the same two errors
