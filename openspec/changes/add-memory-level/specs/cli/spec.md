# Spec Delta

## ADDED Requirements

### Requirement: Choosing what to check
`zct check --only memory` SHALL check at the memory level. Any other value SHALL be a bad argument. `--strict` SHALL work with and without it.

#### Scenario: Unknown value
- **WHEN** a user runs `zct check --only speed src`
- **THEN** zct prints an error that names `memory`, and exits with status 2

### Requirement: Checking every file
With `--all`, zct SHALL check each function of the files and directories given as if each file started with `//@ check`. Files that it reaches only through imports SHALL need their own line.

#### Scenario: Project without annotations
- **WHEN** a user runs `zct check --all --only memory src` on a project that has no `//@` line
- **THEN** zct checks each function of each file under `src`
