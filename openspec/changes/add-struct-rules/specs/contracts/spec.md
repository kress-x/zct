# Spec Delta

## MODIFIED Requirements

### Requirement: Postconditions
`//@ ensures |r| P` before a function SHALL state that `P` holds for its return value `r` on every return. Several `ensures` lines SHALL all hold. For an `E!T` return type, `r` SHALL be the success value, and for `?T` or `E!?T` the payload, so `P` says nothing about a `null`. An `ensures` without a capture SHALL hold wherever the function returns no error, a `null` included. Callers SHALL get `P` as a fact after the call. Two calls SHALL be two values, unless the arguments are equal and the function's result depends on them and on memory that nothing wrote in between alone.

#### Scenario: Return that breaks the postcondition
- **WHEN** a function with `//@ ensures |r| r <= xs.len` returns `xs.len + 1` on some path
- **THEN** zct reports an error at that `return`

#### Scenario: Caller uses the postcondition
- **WHEN** checked code sets `const n = count(xs, v);`, proves `n > 0` and indexes `xs[n - 1]`, and `count` ensures `r <= xs.len`
- **THEN** zct proves the index in bounds

#### Scenario: Postcondition of an optional
- **WHEN** `find` has `//@ ensures |i| i < xs.len` and returns `?usize`, and checked code reads `xs[i]` in `if (find(xs)) |i|`
- **THEN** zct proves the index in bounds, and `return null` in `find` claims nothing

#### Scenario: Two calls are two values
- **WHEN** checked code calls `f(xs)` twice, writes `xs[0]` between the calls, and asserts that the results are equal
- **THEN** zct reports an error at the assert

#### Scenario: Postcondition without a capture
- **WHEN** `pop` has `//@ ensures self.len <= self.buf.len`, returns `?u8`, and has a path that sets `self.len` too large and returns `null`
- **THEN** zct reports the postcondition at that `return null`
