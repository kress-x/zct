# Spec Delta

## ADDED Requirements

### Requirement: Conditions about the target
A condition on `builtin` or on constants that zct can work out for the target SHALL have its value, with or without `comptime`, and zct SHALL check only the branch that the compiler keeps.

#### Scenario: Branch for another system
- **WHEN** `zct check --target x86_64-linux` checks a function that returns early `if (comptime builtin.os.tag == .windows)`
- **THEN** zct reports nothing about the branch for Windows, and checks what follows

### Requirement: Compile-time conditions zct cannot work out
A `comptime` condition that zct cannot work out, such as a build option, SHALL be one unknown bool for each different text of it in a function, the same at each use.

#### Scenario: Same option twice
- **WHEN** a checked function opens a file under `if (comptime options.log)` and closes it under the same condition later
- **THEN** zct reports no leak

### Requirement: Points that no error leaves
`errdefer comptime unreachable;` SHALL do nothing.

#### Scenario: After the last failure
- **WHEN** a checked function runs `errdefer comptime unreachable;` and nothing after it can fail
- **THEN** zct reports nothing about it, and still checks the ownership of the function

### Requirement: Floats
Float literals, arithmetic, comparisons, and conversions between floats and from integers SHALL give any value of their type. `@intFromFloat` SHALL give any value of its type and count as an unchecked operation, since it traps if the value does not fit.

#### Scenario: Scale
- **WHEN** a checked function computes `const w: u32 = @intFromFloat(@as(f32, @floatFromInt(n)) * 1.5);` and then reads `xs[w]`
- **THEN** zct reports only the index, and counts one unchecked operation

### Requirement: Bit casts
`@bitCast` and `@fromBackingInt` SHALL give any value of the result type if neither type holds a pointer. Otherwise they SHALL be pointer casts.

#### Scenario: Flags from an integer
- **WHEN** a checked function runs `const f: Flags = @bitCast(byte);` on a packed struct of bools
- **THEN** zct reports nothing, and knows nothing of the fields of `f`

### Requirement: Pointers of slices
`xs.ptr` SHALL be a many-item pointer that borrows from what `xs` borrows from.

#### Scenario: Pointer passed to C
- **WHEN** a checked function calls `c.write(fd, xs.ptr, xs.len)`
- **THEN** zct reports no unsupported construct

#### Scenario: Pointer used after a free
- **WHEN** a checked function keeps `const p = buf.ptr;`, frees `buf` and passes `p` to a call
- **THEN** zct reports a use after free

### Requirement: Captures by pointer and of the tag
In a `switch`, `|*v|` SHALL be a pointer to the payload of the active variant, and `|v, tag|` SHALL also name the tag. An assignment to a field or an element of a payload SHALL be read as one to a field of a struct.

#### Scenario: Payload changed in place
- **WHEN** a checked function runs `switch (self.state) { .open => |*o| o.count = 0, else => {} }`
- **THEN** zct reports nothing, and forgets what it knew of `self.state`

### Requirement: Pointer casts on trust
In a statement after `//@ ignore cast "<reason>"`, `@ptrCast`, `@alignCast`, `@constCast`, `@ptrFromInt`, `@fieldParentPtr` and a bit cast with a pointer SHALL give any value of the result type that borrows from what the operand borrows from. zct SHALL forget what it knew of all memory at that statement, and at each later write through the result or a copy of it. Without the comment they SHALL be unsupported constructs, as before.

#### Scenario: Context of a callback
- **WHEN** `//@ ignore cast "start() registers a *Self"` comes before `const self: *Self = @ptrCast(@alignCast(ctx));`
- **THEN** zct checks the rest of the function with `self` as a `*Self`

#### Scenario: Write through the result
- **WHEN** a checked function knows `xs[0] == 7`, writes through a pointer from such a cast, and asserts `xs[0] == 7`
- **THEN** zct reports that it cannot prove the assert

#### Scenario: Cast without a reason
- **WHEN** a checked function uses `@ptrCast` without the comment
- **THEN** zct reports an unsupported construct, with a hint that names `ignore cast`

## MODIFIED Requirements

### Requirement: Unsupported code is an error
A construct zct cannot translate in a checked function SHALL be an error at that construct, never a silent pass. Unsupported constructs SHALL include inline assembly, pointer casts without an `ignore cast` comment, and comptime metaprogramming such as `inline for`. A type zct cannot read, such as `[*]T`, `anyopaque`, or a union with no tag, SHALL be opaque.

#### Scenario: Inline assembly in a checked function
- **WHEN** a checked function contains `asm volatile`
- **THEN** zct reports an unsupported-construct error at it and exits with status 1

#### Scenario: Unsupported construct in a trusted function
- **WHEN** a `trusted` function uses `@ptrCast`
- **THEN** zct reports no error for it, because it does not check trusted bodies
