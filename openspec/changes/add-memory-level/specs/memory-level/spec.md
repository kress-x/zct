# Spec Delta

## ADDED Requirements

### Requirement: Errors of the memory level
With `--only memory`, zct SHALL report ownership errors, reads of undefined memory, thread errors, unsupported constructs, and errors in annotations, and no claim that a Debug or ReleaseSafe build of Zig checks when it runs. It SHALL say so in the summary line.

#### Scenario: Index that may be out of bounds
- **WHEN** `zct check --only memory` runs on a function that reads `xs[i]` with nothing known of `i`
- **THEN** zct reports nothing, and exits with status 0

#### Scenario: Use after free
- **WHEN** it runs on a function that reads `buf[0]` after `gpa.free(buf)`
- **THEN** zct reports the use after free, and exits with status 1

#### Scenario: Path that a trap ends
- **WHEN** it runs on a function that frees `buf` only on the paths where `xs[i]` is in bounds
- **THEN** zct reports no leak for a path on which the index would trap

### Requirement: Traps that are off
The memory level SHALL report a claim that Zig does not check at run time even in ReleaseSafe, and each claim inside code that turns the checks off with `@setRuntimeSafety(false)`.

#### Scenario: Checks turned off
- **WHEN** a checked function starts with `@setRuntimeSafety(false);` and reads `xs[i]` with nothing known of `i`
- **THEN** zct reports the index at the memory level too

### Requirement: Strict runs
With `--strict`, each ownership trust gap, and each unchecked call that gets or returns memory, SHALL be an error at the call that says what zct could not see. Code after `//@ trusted`, `ignore borrow` or `ignore cast` SHALL stay allowed, since a person has vouched for it.

#### Scenario: Function without source
- **WHEN** `zct check --strict` runs on code that passes an allocation to a function of a module zct cannot find
- **THEN** zct reports an error at the call that names the function

#### Scenario: Trusted wrapper
- **WHEN** the same call stands in a `//@ trusted` function
- **THEN** zct reports nothing, and counts the function as trusted

### Requirement: What a clean run says
When `--only memory --strict` finds no error, the line before the summary SHALL say that the checked code has no use after free, double free, leak, dangling pointer, read of undefined memory or data race in a build with safety checks, and give the number of trusted functions, ignored conflicts and trusted casts that this rests on. It SHALL leave out each class that this version of zct does not check.

#### Scenario: Nothing taken on trust
- **WHEN** such a run on 40 functions finds no error and no trusted code
- **THEN** zct prints that line with `0 trusted`

#### Scenario: Calls from outside
- **WHEN** code that zct does not check calls a checked function
- **THEN** the line says that it covers the checked functions only, for arguments that point to live memory
