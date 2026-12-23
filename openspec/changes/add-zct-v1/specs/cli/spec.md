# Command line

## Purpose

Defines how people, agents and build scripts run zct: its commands, how it finds the files and modules to check, its exit codes, and the `zig build check` step a consumer project adds.

## ADDED Requirements

### Requirement: zct check
`zct check <paths...>` SHALL check every `.zig` file in the files and directories given, recursing into directories, and print diagnostics and the summary.

#### Scenario: Check a directory
- **WHEN** a user runs `zct check src` on a directory with nested `.zig` files
- **THEN** zct checks every `.zig` file under `src`

#### Scenario: Path that does not exist
- **WHEN** a user runs `zct check missing.zig`
- **THEN** zct prints an error naming the path and exits with status 2

### Requirement: Exit codes
zct SHALL exit with status 0 when it reports no error, 1 when it reports at least one error in the checked code, and 2 when it cannot run, such as for a bad argument or an unreadable file. Warnings SHALL NOT change the exit status.

#### Scenario: Errors in checked code
- **WHEN** `zct check` reports one overflow error and two warnings
- **THEN** it exits with status 1

#### Scenario: Warnings only
- **WHEN** `zct check` reports only warnings
- **THEN** it exits with status 0

### Requirement: Setting the borrow rule
`zct check --borrows <level>` SHALL report borrow conflicts at that level, `error` or `warning`, and as errors without the option. Any other level SHALL be a bad argument.

#### Scenario: Default
- **WHEN** `zct check src` finds one borrow conflict and nothing else
- **THEN** it reports an error and exits with status 1

#### Scenario: Unknown level
- **WHEN** a user runs `zct check --borrows off src`
- **THEN** zct prints an error that names `error` and `warning`, and exits with status 2

### Requirement: Standard library source
zct SHALL read the types that the standard library declares in its source, in the `std` directory of the Zig that built zct or of the one `--zig-lib-dir <path>` names, and only the files that checked code names something of. When it cannot read them, those types SHALL be opaque.

#### Scenario: Type from the library
- **WHEN** a checked function calls `std.mem.startsWith` and uses the result as a `bool`
- **THEN** zct translates the use, and counts the call as unchecked

#### Scenario: No library
- **WHEN** `zct check --zig-lib-dir nowhere src` runs and `src` calls `std.mem.count` and divides the result
- **THEN** zct reports an unsupported-construct error at the division

### Requirement: Imports and modules
zct SHALL resolve names across the files given by following relative `@import` paths, and named imports passed as `--module <name>=<path>`. An `@import` of a name it cannot resolve, other than `std`, SHALL make calls through it unchecked calls.

#### Scenario: Named module
- **WHEN** `zct check --module util=lib/util.zig src` runs and `src/main.zig` calls a checked function through `@import("util")`
- **THEN** zct checks the call against that function's precondition

#### Scenario: Unresolved module
- **WHEN** a checked file calls through `@import("extra")` and no `--module extra=...` is given
- **THEN** zct treats the call as an unchecked call and names it in the summary notes

### Requirement: Parse errors
A file the Zig parser rejects SHALL be reported with the Zig parser's error at its location, and zct SHALL exit with status 1.

#### Scenario: Syntax error in a checked file
- **WHEN** a file given to `zct check` has a missing semicolon
- **THEN** zct prints the parse error at its `file:line:col` and exits with status 1

### Requirement: zct is a Zig package
zct SHALL be usable as a Zig package dependency that exposes a `zct` executable artifact, so a consumer project can add a `check` step with `b.dependency("zct", .{})` and `b.addRunArtifact`.

#### Scenario: Consumer project check step
- **WHEN** a sample consumer project wires `zig build check` to run `zct check --expect-digest laws.digest src`
- **THEN** `zig build check` fails on a seeded bug in `src` and passes once the bug is fixed

#### Scenario: Plain zig build fails too
- **WHEN** the consumer project makes its install step depend on `check`
- **THEN** plain `zig build` fails on the seeded bug

### Requirement: Supported platforms
zct SHALL build and pass its tests on macOS and Linux with Zig 0.17.1 and no dependency beyond the Zig standard library.

#### Scenario: Tests on both platforms
- **WHEN** `zig build test` runs on klap1-mac (macOS) and klap0-devuan (Linux)
- **THEN** it passes on both
