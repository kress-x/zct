# Spec Delta

## ADDED Requirements

### Requirement: Facts about a local across a call that takes its address
When checked code passes `&x`, or calls a method of the local `x` that takes a pointer, zct SHALL prove the callee's precondition from what it knows about `x`, its integer fields and the lengths of its slice fields. After the call it SHALL know of `x` what the callee's `ensures` says about what the pointer points at. When the callee may return an error, that SHALL hold only on the path where it did not. The same SHALL hold where `x` is a field of a local, or of what a pointer points at.

#### Scenario: Precondition about a field
- **WHEN** `s.len <= s.buf.len` is known and `push` asserts `self.len <= self.buf.len`
- **THEN** zct proves the call `s.push(1)`

#### Scenario: Postcondition about a field
- **WHEN** `push` has `//@ ensures |_| self.len <= self.buf.len` and the code calls `try s.push(1)` twice
- **THEN** zct proves the second call from the first

#### Scenario: Error between two calls
- **WHEN** the code runs `s.push(1) catch return s.items().len;` and `items` asserts `self.len <= self.buf.len`
- **THEN** zct reports the precondition of `items` on the path of the error, and not after it

#### Scenario: Field behind a pointer
- **WHEN** a method of `Parser` asserts `self.stack.len <= self.stack.buf.len` and calls `try self.stack.push('(')`
- **THEN** zct proves the call, and knows the same of `self.stack` after it

#### Scenario: Changed since the call
- **WHEN** the code keeps the result of `s.push(1)` in a `const`, assigns `s.len`, and then runs `try` on the result
- **THEN** zct knows nothing of the new `s.len` from what `push` promised

#### Scenario: Nothing promised
- **WHEN** a method takes `*Stack` and has no `ensures`
- **THEN** zct knows only the types of the fields of `s` after the call
