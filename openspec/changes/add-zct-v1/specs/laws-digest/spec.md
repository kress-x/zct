# Laws digest

## Purpose

Stops an agent from passing a check by weakening the specs: zct prints a digest of everything that states intent, and the build fails when it differs from the digest a human committed.

## ADDED Requirements

### Requirement: What the digest covers
The laws digest SHALL cover every law without its ghost lines, every spec function, the contract of every `pub` checked function, the files and functions marked `//@ check`, the `trusted` functions, and every `ignore` comment with its reason and the statement it covers. It SHALL leave out lemmas, ghost proof steps and the contracts of private functions.

#### Scenario: Deleting a public precondition
- **WHEN** an agent removes a leading assert from a `pub` checked function
- **THEN** the digest changes

#### Scenario: Removing a check line
- **WHEN** an agent deletes `//@ check` from the top of a file
- **THEN** the digest changes

#### Scenario: Editing a spec function
- **WHEN** an agent changes the body of a `//@ spec` function
- **THEN** the digest changes

#### Scenario: Marking a function trusted
- **WHEN** an agent adds `//@ trusted` before a function
- **THEN** the digest changes

#### Scenario: Ignoring a borrow conflict
- **WHEN** an agent adds an `ignore` comment, changes its reason, or changes the statement after it
- **THEN** the digest changes

#### Scenario: Adding a proof step
- **WHEN** an agent adds a ghost proof step to a law, or changes the contract of a private function
- **THEN** the digest stays the same

### Requirement: Digest is stable across formatting
The digest SHALL depend only on the parsed content it covers, not on whitespace, line breaks, plain `//` comments, or the order of files on the command line.

#### Scenario: zig fmt does not change the digest
- **WHEN** `zig fmt` reformats a file without changing its tokens
- **THEN** the digest stays the same

#### Scenario: Paths in another order
- **WHEN** `zct laws` runs with the same paths in a different order
- **THEN** it prints the same digest

### Requirement: zct laws prints the covered text
`zct laws <paths...>` SHALL print everything the digest covers, grouped by file, followed by the digest.

#### Scenario: Reviewing laws
- **WHEN** a human runs `zct laws src`
- **THEN** zct prints each covered law, spec function, public contract, check marker, trusted function and `ignore` comment, then the digest, and exits with status 0

### Requirement: Expected digest fails the build
`zct check --expect-digest <file> <paths...>` SHALL fail with an error when the computed digest differs from the one stored in `<file>`, and the error SHALL print both digests.

#### Scenario: Weakened law
- **WHEN** an agent weakens a law's claim and `laws.digest` still holds the old digest
- **THEN** `zct check --expect-digest laws.digest src` exits with status 1 and prints the stored and computed digests

#### Scenario: Digest file updated by a human
- **WHEN** a human runs `zct laws`, reviews the output and writes the new digest to `laws.digest`
- **THEN** `zct check --expect-digest laws.digest src` passes the digest check
