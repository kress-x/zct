# Spec Delta

## MODIFIED Requirements

### Requirement: Unsupported code is an error
A construct zct cannot translate in a checked function SHALL be an error at that construct, never a silent pass. Unsupported constructs in v1 SHALL include inline assembly, `@ptrCast`, and comptime metaprogramming such as `inline for`. A type zct cannot read, such as `[*]T`, `anyopaque`, or a union with no tag, SHALL be opaque.

#### Scenario: Inline assembly in a checked function
- **WHEN** a checked function contains `asm volatile`
- **THEN** zct reports an unsupported-construct error at it and exits with status 1

#### Scenario: Unsupported construct in a trusted function
- **WHEN** a `trusted` function uses `@ptrCast`
- **THEN** zct reports no error for it, because it does not check trusted bodies

### Requirement: Generic functions checked per instantiation
A function with `comptime T: type` or `anytype` parameters SHALL be checked once for each concrete type a checked caller passes. An error in its body SHALL carry a note naming the instantiation and the call that caused it. A generic function that no checked code of its file calls with types zct knows SHALL be checked once with each such parameter opaque, and an error in it SHALL carry a note saying so.

#### Scenario: Numeric generic
- **WHEN** checked code calls `max(u8, a, b)` and `max(i32, c, d)` on `fn max(comptime T: type, a: T, b: T) T`
- **THEN** zct checks the body once with `T = u8` and once with `T = i32`

#### Scenario: Error inside one instantiation
- **WHEN** a generic body overflows only for `T = u8`
- **THEN** the error carries a note naming `T = u8` and the call site that passed it

#### Scenario: No checked caller
- **WHEN** `fn Ring(comptime T: type) type` returns a struct whose method computes `self.len + n` on two `usize`, and no checked code uses `Ring`
- **THEN** zct reports the overflow, with a note that no checked code calls the method

#### Scenario: Known type from a function without a caller
- **WHEN** a generic function that no checked code calls itself calls `next(u8, n)`
- **THEN** zct checks `next` with `T = u8` alone

#### Scenario: Arithmetic on the unknown type
- **WHEN** a generic function that no checked code calls adds two values of type `T`
- **THEN** zct reports no overflow for that addition

## ADDED Requirements

### Requirement: Built-ins without an effect
In a checked function, `@branchHint`, `@setEvalBranchQuota`, `@setRuntimeSafety` and `@setFloatMode` SHALL do nothing, and so SHALL a `comptime` block.

#### Scenario: Hint in a branch
- **WHEN** a checked function runs `@branchHint(.cold)` where `xs.len == 0`, returns there, and then reads `xs[1]`
- **THEN** zct reports only the index

### Requirement: Built-ins that only give a value
`@bitSizeOf` and `@sizeOf` of an integer type of 8, 16, 32, 64 or 128 bits SHALL be that constant. `@hasDecl`, `@hasField` and `@inComptime` SHALL be any bool, and `@src`, `@typeInfo`, `@offsetOf`, `@field`, and `@bitSizeOf` and `@sizeOf` of other types any value of an opaque type. zct SHALL assume that code may write a field through what `@field` gives.

#### Scenario: Tracing call on the first line
- **WHEN** a checked function starts with `const zone = trace(@src());` and later leaks an allocation
- **THEN** zct reports the leak, and nothing about `@src`

#### Scenario: Size of an integer
- **WHEN** a checked function reads `xs[n]` where only `n > @bitSizeOf(u64)` is known
- **THEN** zct reports the index, with `n > 64` among the known facts

#### Scenario: Write through a field by name
- **WHEN** a checked function sets `p.x = 1`, calls `set(&@field(p, "x"))`, and then reads `xs[0]` where `p.x != 1`
- **THEN** zct reports the index, since `set` may have changed `p.x`

#### Scenario: Cast of a pointer
- **WHEN** a checked function uses `@ptrCast`
- **THEN** zct still reports it as an unsupported construct

### Requirement: Labeled switches
`continue :label value` in a labeled `switch` SHALL check the switch again with `value`, as the next iteration of a loop, so zct SHALL rely on no fact about variables the switch assigns except what the operand's prong shows.

#### Scenario: Counting down through continue
- **WHEN** one prong of `tag: switch (tags[i])` runs `i -= 1; continue :tag tags[i];` with only `i > 0` tested before the switch
- **THEN** zct reports that `i - 1` may go below 0

#### Scenario: Test in the prong
- **WHEN** that prong first runs `if (i == 0) return null;`
- **THEN** zct reports nothing about `i - 1`

### Requirement: Array lengths named in the standard library
An array length that names an integer constant of the standard library SHALL be that constant for the target zct assumes. Where zct cannot evaluate the constant, the length SHALL be one unknown number, the same at each use of the name.

#### Scenario: Path buffer
- **WHEN** a checked function declares `var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;`, returns an error if `buf.len < n`, and then writes `buf[n]`
- **THEN** zct reports that it cannot prove `n < buf.len`

#### Scenario: Room for one more
- **WHEN** the test is `buf.len <= n` instead
- **THEN** zct reports nothing about the write

### Requirement: Fields outside the standard library table
A read of a field of a standard library type that zct's table does not declare SHALL give any value of an opaque type, not an unsupported-construct error.

#### Scenario: Field left out of the table
- **WHEN** a checked function reads such a field and then reads `xs[3]` with nothing known of `xs.len`
- **THEN** zct reports only the index
