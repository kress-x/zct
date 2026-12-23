# Diagnostics

## Purpose

Defines what zct prints, so people, editors and agents can read and parse it: errors and notes in the Zig compiler's format, counterexample values, warnings, and a summary that names every trusted assumption.

## ADDED Requirements

### Requirement: Zig compiler format
Every error, warning and note SHALL be one line of the form `<path>:<line>:<col>: error|warning|note: <message>`, pointing at the Zig token the message is about, as the Zig compiler prints them.

#### Scenario: Overflow error location
- **WHEN** zct cannot prove `a + b` fits in `u32` at line 9, column 15 of `src/stats.zig`
- **THEN** it prints `src/stats.zig:9:15: error: cannot prove a + b <= 4294967295 (u32 overflow)`

### Requirement: Errors say what was not proven
An error for an unfilled obligation SHALL state the claim zct could not prove, in Zig syntax, and the kind of obligation, such as overflow, bounds or precondition. It SHALL be followed by a note listing the facts zct knew that share a variable with the claim.

#### Scenario: Known facts note
- **WHEN** the overflow error for `a + b` is reported
- **THEN** the next line is a note such as `known facts: a <= 4294967295, b <= 4294967295`

#### Scenario: Broken precondition at a call
- **WHEN** a call breaks the callee's precondition
- **THEN** the error is at the call, and a note points at the callee's leading assert

### Requirement: Counterexample values
When an obligation stays unfilled, zct SHALL try to find integer values for the variables that satisfy the facts and break the claim, and SHALL show them in a note only after checking that the facts and the negated claim evaluate to true on them, products included. When it finds none, the error SHALL stand without the note.

#### Scenario: Real failing input
- **WHEN** `average(a: u32, b: u32)` overflows on `a + b`
- **THEN** a note such as `the facts allow a = 1, b = 4294967295` follows, with values that do overflow

#### Scenario: Values that only satisfy weakened facts
- **WHEN** the facts were lost for a variable a loop modifies without an invariant
- **THEN** the note still holds values that satisfy the remaining facts, and the error is reported whether or not the program can reach them

### Requirement: Hints for common fixes
An overflow, bounds, division or unwrap error SHALL end with a note suggesting a fix, such as a precondition bound, a wrapping operator, a loop invariant or an `if` test.

#### Scenario: Overflow hint
- **WHEN** the overflow error for `a + b` is reported
- **THEN** the last note suggests asserting a bound at the start of the function or using `+%`

### Requirement: Summary line
As its last line, `zct check` SHALL print one summary line with the number of functions checked, laws proven, trusted functions, unchecked calls, calls from unchecked code, ownership trust gaps, and the laws digest. It SHALL also give the number of unchecked operations, and of ignored borrow conflicts, when there are any.

#### Scenario: Summary of a run
- **WHEN** `zct check src` finishes
- **THEN** its last line has the form `zct: 14 functions checked, 3 laws proven, 1 trusted, 2 unchecked calls, 1 call from unchecked code, 0 ownership gaps, laws digest 3f2a9c1e`

### Requirement: Trust gaps are named
Before the summary line, zct SHALL print one note per trusted function, unchecked callee, unchecked generic, type with unchecked operations and ownership trust gap, each at its source location, so every assumption made on trust is listed. Calls from unchecked code are already warnings at the call.

#### Scenario: Listing trusted functions
- **WHEN** `zct check src` runs on code with one `trusted` function
- **THEN** zct prints a note at that function's `fn` token naming it as trusted, before the summary line

### Requirement: Ignored conflicts are named
Before the summary line, zct SHALL print one note per `ignore` comment that hides a borrow conflict, at the comment, with its reason.

#### Scenario: Listing an ignored conflict
- **WHEN** `zct check src` runs on code where `//@ ignore borrow "add() never touches names"` hides one conflict
- **THEN** zct prints a note at the comment that holds `add() never touches names`, and the summary line counts `1 ignored borrow conflict`

### Requirement: Unsupported constructs are named
An unsupported-construct error SHALL name the construct and, where one exists, the way around it, such as a `trusted` wrapper.

#### Scenario: Unsupported call
- **WHEN** a checked function calls a function whose return type is `if (wide) u16 else u8`
- **THEN** the error names the function and suggests a `trusted` wrapper with a contract
