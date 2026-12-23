# Spec Delta

## Purpose

Defines which preconditions zct proposes for the claims it cannot prove, and what must hold before it proposes one.

## ADDED Requirements

### Requirement: Suggested preconditions
For an obligation it cannot prove in a checked function, `zct suggest` SHALL look for a condition that, asserted at the start of the function, makes the obligation hold. It SHALL print the first it finds as `file:line:col: suggestion: assert(<condition>);`, at the place where the line goes, with a note that names the errors it removes. It SHALL change no file. An obligation without a suggestion SHALL be counted in the last line.

#### Scenario: Index from a parameter
- **WHEN** `fn get(xs: []const u8, i: usize) u8 { return xs[i]; }` is checked
- **THEN** zct suggests `assert(i < xs.len);` at the first line of the body

#### Scenario: Nothing found
- **WHEN** no condition that zct tries makes an obligation hold
- **THEN** zct prints no suggestion for it, and the last line counts it

### Requirement: A suggestion has been checked
zct SHALL suggest a condition only after checking the function with it, when the obligation is proven and the function has no error that it did not have before. zct SHALL NOT suggest a condition that it finds no input to meet together with the function's other preconditions.

#### Scenario: Condition that no input meets
- **WHEN** an obligation could only be proven because the condition is false for every input, as `assert(false)` is
- **THEN** zct does not suggest it

#### Scenario: New error elsewhere in the function
- **WHEN** a condition removes one error and causes another in the same function
- **THEN** zct does not suggest it

### Requirement: A suggestion can be pasted
A suggested condition SHALL name only parameters and declarations visible at the start of the function, SHALL change nothing, and SHALL NOT overflow or trap when it is evaluated.

#### Scenario: Sum that would overflow in the assert
- **WHEN** `a + b` may overflow for two `u8` parameters
- **THEN** zct suggests `assert(a <= 255 - b);`, and not `assert(a + b <= 255);`

#### Scenario: Value that exists only later
- **WHEN** an obligation is about a local that a loop changes
- **THEN** zct suggests nothing that names the local

### Requirement: What a suggestion asks of callers
A suggestion SHALL come with a note for each call in the files given that would then have to prove the condition and cannot, up to three, and with the number of the others. When several conditions work, zct SHALL prefer the one that the fewest calls fail to prove.

#### Scenario: Caller that may pass an empty slice
- **WHEN** a suggested `assert(line.len > 0);` fails at one call
- **THEN** a note points at that call

#### Scenario: Bug in the caller
- **WHEN** a function is right and its caller passes a bad index
- **THEN** the note at the call shows where the condition fails, so that the reader can fix the call instead

### Requirement: Suggestions stay out of a check
`zct check` SHALL print no suggestions and take no longer because of them.

#### Scenario: Same output
- **WHEN** `zct check src` runs before and after this change on code without `@compileLog`
- **THEN** its output is the same
