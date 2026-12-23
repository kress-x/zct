# Spec Delta

## Purpose

Defines rules that belong to a struct type: how code states one, where zct relies on it, and where zct proves that the code keeps it.

## ADDED Requirements

### Requirement: Stating a struct's rule
`//@ invariant |s| P` before a `const` declaration of a struct SHALL state that `P` holds for every value `s` of that type. The capture SHALL be required, since the value has no other name. `P` SHALL be a condition that an `ensures` could state about `s` alone: it MUST NOT name a `var` or call a function that zct does not prove to end. Several lines SHALL all hold.

#### Scenario: Length within a buffer
- **WHEN** `//@ invariant |s| s.len <= s.buf.len` comes before `const Stack = struct {`
- **THEN** a checked `fn items(self: *const Stack) []const u8 { return self.buf[0..self.len]; }` has no error, with no assert in it

#### Scenario: No capture
- **WHEN** the line reads `//@ invariant len <= buf.len`
- **THEN** zct reports an error at the line that asks for a capture

#### Scenario: Struct without a name of its own
- **WHEN** the line comes before a `return struct {` in a generic function
- **THEN** zct reports an error that says it reads no rule there

### Requirement: Where zct relies on the rule
zct SHALL take the rule as a fact about each value of the type that a checked function gets: as a parameter, behind a pointer parameter, as the result of a call, as a field of a struct it gets, from an optional or error union, and in memory after a call that may have changed it.

#### Scenario: Struct in a struct
- **WHEN** a `Parser` has a field `stack: Stack`, and a checked method of `Parser` calls `self.stack.push('(')`
- **THEN** zct proves the call without a rule for `Parser`

#### Scenario: After a call that changes the value
- **WHEN** a checked function calls `s.push(1)` and then reads `s.buf[0..s.len]`
- **THEN** zct reports no error

### Requirement: Where zct proves the rule
zct SHALL prove the rule for each value of the type that checked code makes with a struct literal, for each constant and variable that a checked file declares, and after code assigns a field that the rule names. An unproven rule SHALL be an error at the literal or the assignment, with a note that points at the rule.

#### Scenario: Step too large
- **WHEN** `push` runs `self.len += 2` after it tested `self.len < self.buf.len`
- **THEN** zct reports that it cannot prove `self.len <= self.buf.len`, with values that break it

#### Scenario: Literal that breaks the rule
- **WHEN** checked code writes `Stack{ .buf = &.{}, .len = 1 }`
- **THEN** zct reports the rule at the literal

#### Scenario: Constant that breaks the rule
- **WHEN** a checked file declares `const bad: Stack = .{ .buf = &.{}, .len = 1 };` and no function uses it
- **THEN** zct reports the rule at the literal

### Requirement: Address of a field that a rule names
When code passes the address of a field that the rule names to a checked function, or to a `trusted` one with an `ensures`, zct SHALL prove the rule after the call from what the callee's `ensures` says of the field, also on the path where the callee returned an error. zct SHALL report as unsupported such an address that code keeps, and a call that gets both the address and a pointer to the whole value.

#### Scenario: Address of a field
- **WHEN** a method calls `zero(&self.len)`, and `zero` has `//@ ensures n.* == 0`
- **THEN** zct proves `self.len <= self.buf.len` after the call, and reports the rule at the call when `zero` has no `ensures`

#### Scenario: Kept address
- **WHEN** a method runs `const n = &self.len;`
- **THEN** zct reports an unsupported construct at the address

### Requirement: Fields that change together
Assignments to fields of the same value that follow each other directly SHALL count as one change, after which zct proves the rule once, at the last of them. The same SHALL hold for the items of a destructuring. What they assign MAY read any value, but an assignment that runs other code or has more than one path SHALL NOT join the ones before it, and neither SHALL one to a value that is reached through a pointer in memory.

#### Scenario: Two fields that change together
- **WHEN** a method runs `self.buf = new;` and then `self.len = 0;`, and the rule holds only after both
- **THEN** zct reports no error

#### Scenario: Undefined value
- **WHEN** code declares `var s: Stack = undefined;` and assigns every field before it passes `&s`
- **THEN** zct proves the rule at the call, and not at the declaration

#### Scenario: Pointer that the change can move
- **WHEN** code runs `l.next.low = 9;`, `l.next.next = other;` and `l.next.high = 20;`, and the rule is `n.low <= n.high`
- **THEN** zct reports the rule at the first line, since `l.next` may be `l`

### Requirement: No one else sees a broken rule
zct SHALL prove the rule of a changed value before a call, a return, an error return, the end of the block or of a loop's body, and a read of another value of the type through a pointer, or SHALL NOT rely on the rule of any value there.

#### Scenario: Early return between two changes
- **WHEN** a `try` that may return an error stands between two assignments that only together keep the rule
- **THEN** zct reports the rule as broken there

#### Scenario: Two pointers to one value
- **WHEN** a function with parameters `a: *Stack` and `b: *Stack` breaks the rule of `a.*` and then reads `b.buf[0..b.len]`
- **THEN** zct reports the rule as broken at the assignment, before that read

### Requirement: Code that zct does not check
zct SHALL assume that unchecked and `trusted` code keeps the rule. For each unchecked function in the files given that assigns a field the rule names, zct SHALL print a note, and the summary SHALL count these functions when there are any.

#### Scenario: Unchecked method
- **WHEN** an unchecked method of `Stack` assigns `self.len`
- **THEN** a note names the method, and the exit status stays 0 if there are no errors
