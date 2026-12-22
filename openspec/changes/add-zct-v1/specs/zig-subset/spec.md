# Zig subset

## Purpose

Defines which Zig code zct can check, what it does with code it cannot translate, and how checked code meets generics, the standard library and unchecked code.

## ADDED Requirements

### Requirement: Supported constructs
zct SHALL translate these constructs in checked functions: `const` and `var`, assignment, `if`, `switch`, `while` and `for` with `break` and `continue`, calls of functions and of methods, `return`, integer and bool operators, slices and arrays, optionals, error unions with `try`, `catch` and `orelse`, structs, enums, tagged unions, single-item pointers `*T` and `*const T`, allocator calls, `defer` and `errdefer`.

#### Scenario: Function using every supported construct family
- **WHEN** a checked function allocates a buffer, fills it in a `for` loop, switches on a tagged union and returns an error union, with `defer` freeing the buffer
- **THEN** zct checks it without an unsupported-construct error

### Requirement: Expressions that leave their statement
A `try`, a `return`, `break` or `continue`, a labeled block or a loop that yields a value SHALL be usable anywhere in a statement. On each path, zct SHALL check the parts of the statement in the order Zig evaluates them, and a part evaluated before the path splits SHALL keep its value.

#### Scenario: Operand read before a call changes it
- **WHEN** a checked function holds 5 in `x`, and `bump`, which adds 1 to `x`, returns 1
- **THEN** zct proves that `x + try bump(&x)` is 6, and not that it is 7

### Requirement: Inline prongs
An `inline` prong of a `switch` on a union SHALL be checked once for each of its variants, with its capture of that variant's type, and the capture of `inline else` SHALL be the payload. A call in it SHALL call the function that each variant's type gives.

#### Scenario: Two methods behind one call
- **WHEN** a checked function indexes a `*const [10]u8` with `x.get()` in `inline .a, .b => |x|`, and only `a`'s `get` ensures a result below 10
- **THEN** zct reports one error, that it cannot prove `x.get() < 10`

### Requirement: Constants worked out
zct SHALL know the value of a `const` of a container that is made of integer literals, other such constants, the `len` of a constant array, `std.math.maxInt`, `std.math.minInt`, `@as` and integer operators. Any other constant SHALL be any value of its type, the same at each read.

#### Scenario: Index below a constant size
- **WHEN** a checked function reads `page[mask]` from a `*const [size]u8`, with `const size = 4 * 1024;` and `const mask = size - 1;` in its file
- **THEN** zct proves the index in bounds

### Requirement: Values of branches
The value of an `if`, `switch`, `orelse` or `catch` SHALL keep what each of its paths knows, until the function has so many paths that zct merges them. The value SHALL then be any value of its type.

#### Scenario: Index chosen by a test
- **WHEN** a checked function sets `const i: usize = if (last) 2 else 0;` and reads `xs[i]` from a `*const [3]u8`
- **THEN** zct proves the index in bounds

### Requirement: Loop counters
In and after a loop that only adds to an unsigned local, zct SHALL know that the local is at least what it was before the loop. In and after one that only subtracts from it, zct SHALL know that it is at most that.

#### Scenario: Counter that starts at 1
- **WHEN** a checked function sets `var i: usize = 1;`, adds 1 to it in a `while` loop and returns `i - 1`
- **THEN** zct proves that `i - 1` does not overflow

### Requirement: Unsupported code is an error
A construct zct cannot translate in a checked function SHALL be an error at that construct, never a silent pass. Unsupported constructs in v1 SHALL include inline assembly, `@ptrCast`, and comptime metaprogramming such as `inline for` and `@typeInfo`. A type zct cannot read, such as `[*]T`, `anyopaque`, or a union with no tag, SHALL be opaque.

#### Scenario: Inline assembly in a checked function
- **WHEN** a checked function contains `asm volatile`
- **THEN** zct reports an unsupported-construct error at it and exits with status 1

#### Scenario: Unsupported construct in a trusted function
- **WHEN** a `trusted` function uses `@ptrCast`
- **THEN** zct reports no error for it, because it does not check trusted bodies

### Requirement: Opaque types
A value of an opaque type SHALL be usable where only its type matters: as a parameter, a local, a field, an argument, a return value or a payload. A comparison of one SHALL give any bool, and `if`, `switch`, `try`, `catch` and `orelse` on one SHALL check every path. zct SHALL assume that an opaque value may hold or point at a value of any type, so code that may write through one makes zct forget all of memory.

#### Scenario: Opaque field left alone
- **WHEN** a checked function reads the `usize` field of a struct whose other field is a `[*]u8`
- **THEN** zct checks it without an unsupported-construct error

#### Scenario: Index of a many-item pointer
- **WHEN** a checked function indexes a `[*]u8`
- **THEN** zct reports an unsupported-construct error at the index

#### Scenario: Write through an opaque value
- **WHEN** a checked function asserts a fact about `xs[0]` that held before it passed a `*anyopaque` to a call
- **THEN** zct reports that it cannot prove the assert

#### Scenario: Comparison of opaque values
- **WHEN** a checked function sets `n` from 1 to 2 if two `*anyopaque` are equal, then asserts `n == 1`
- **THEN** zct reports that it cannot prove the assert

### Requirement: Unchecked operations
zct SHALL assume that an operation on an opaque value does not trap, count each place in the code where it assumes so, and name each such type in a note. The result SHALL be any value of the type that a declaration gives it, or opaque. An index or a slice of a `[*]T` SHALL be an unsupported-construct error instead.

#### Scenario: Field of an untagged union
- **WHEN** a checked function returns `b.small`, a `u8` field of an untagged union
- **THEN** zct reports no error, and its summary counts 1 unchecked operation

#### Scenario: Claim about the result
- **WHEN** a checked function returns `b.small + 1` as a `u8`
- **THEN** zct reports that it cannot prove `b.small + 1 <= 255`

### Requirement: Destructuring
A destructuring SHALL assign the items of a tuple literal in order, each read after the item before it was stored, as Zig does. It SHALL also take the items of an array, and the parts of an opaque value as opaque values.

#### Scenario: Swap that does not swap
- **WHEN** a checked function runs `a, b = .{ b, a };` and asserts that `b` holds what `a` held before
- **THEN** zct reports that it cannot prove the assert

### Requirement: Operators with bounds
A saturating operator SHALL give the exact result, or the bound of its type that the result passed. The bitwise operators on unsigned integers SHALL give a result within the bounds that their operands set. `@divExact` SHALL have the obligation that nothing remains.

#### Scenario: Masked index
- **WHEN** a checked function reads `table[x & 0x0f]` from a `*const [16]u8`
- **THEN** zct reports no error, and it reports one if the array has 15 items

### Requirement: Tests hold until a write
What a test shows about a value SHALL hold for each later read of the same local, field, pointer target or element on that path, until code may write there. This SHALL cover the active variant of a union, the payload of an optional, and the variant that an enum has or does not have.

#### Scenario: Union tested through a pointer
- **WHEN** a checked function returns if `s.* != .circle`, where `s` is a `*const Shape`, and then reads `s.circle`
- **THEN** zct reports no error

#### Scenario: Write after the test
- **WHEN** a checked function tests `n.count != null` through a pointer, sets `n.count = null`, and then reads `n.count.?`
- **THEN** zct reports that it cannot prove `n.count != null`

### Requirement: Array and string literals
A string literal SHALL be a slice of its length, and an array literal an array of its items. A pointer to an array SHALL be usable as a slice, as in Zig, and slicing a local array SHALL let writes through the slice change the array. `undefined` SHALL be any value of its type.

#### Scenario: Index past a string literal
- **WHEN** a checked function reads `s[3]` after `const s = "abc";`
- **THEN** zct reports that it cannot prove `3 < s.len`

#### Scenario: Write through a slice of a local array
- **WHEN** a checked function sets `buffer[0] = 1`, passes `&buffer` to a function that takes a `[]u8`, and asserts `buffer[0] == 1`
- **THEN** zct reports that it cannot prove the assert

### Requirement: Constants and variables of a file
A checked function SHALL be able to name the constants and variables that its file and types declare. A constant SHALL be the same value at each read, and an array or string constant SHALL keep its length. A variable SHALL be any value of its type at each read.

#### Scenario: Index into a constant array
- **WHEN** a checked function tests `i < names.len`, where `names` is a constant array of its file, and then reads `names[i]`
- **THEN** zct proves the index is in bounds

#### Scenario: Variable read twice
- **WHEN** a checked function returns if `calls > 3`, where `calls` is a `var` of its file, and then asserts `calls <= 3`
- **THEN** zct reports that it cannot prove the assert

### Requirement: Containers are read by declaration
A struct, enum or union SHALL be the same type wherever its declaration is named: in its file, through an `@import`, by a dotted name, by an alias, or by `@This()`. zct SHALL read the fields of a container that contains itself through a pointer or slice.

#### Scenario: Struct of another file
- **WHEN** a checked function takes a `*const geometry.Point`, where `geometry` is an `@import`, and reads its field
- **THEN** zct checks it as it would a struct of the same file

#### Scenario: Linked struct
- **WHEN** a checked function walks `next: ?*Node` from a `*Node`
- **THEN** zct checks it without an unsupported-construct error

### Requirement: Zig types map to exact ranges
Each integer type of up to 128 bits SHALL be the integers in its range. `usize` and `isize` SHALL be treated as 64-bit. `comptime_int` SHALL be unbounded. `f32` and `f64` SHALL be opaque, with uninterpreted operations.

#### Scenario: usize bound
- **WHEN** a checked function adds two `usize` values with no precondition
- **THEN** zct reports that it cannot prove the sum is at most 18446744073709551615

#### Scenario: Float comparison
- **WHEN** a checked function's `ensures` depends on the value of an `f64` computation
- **THEN** zct reports that it cannot prove it, because floats are opaque

### Requirement: Generic functions checked per instantiation
A function with `comptime T: type` or `anytype` parameters SHALL be checked once for each concrete type a checked caller passes. An error in its body SHALL carry a note naming the instantiation and the call that caused it. A generic function that no checked code calls SHALL be listed as unchecked in the summary.

#### Scenario: Numeric generic
- **WHEN** checked code calls `max(u8, a, b)` and `max(i32, c, d)` on `fn max(comptime T: type, a: T, b: T) T`
- **THEN** zct checks the body once with `T = u8` and once with `T = i32`

#### Scenario: Error inside one instantiation
- **WHEN** a generic body overflows only for `T = u8`
- **THEN** the error carries a note naming `T = u8` and the call site that passed it

### Requirement: Standard library contracts
zct SHALL hold built-in contracts for a fixed table of standard library functions and builtins, including `std.math.maxInt`, `std.math.minInt`, `std.debug.assert`, `std.mem.eql`, `std.mem.indexOfScalar`, `@min`, `@max`, `@memcpy`, and the allocator and container functions the ownership capability names. Any other standard library call in a checked function SHALL count as a call to an unchecked function.

#### Scenario: indexOfScalar result in bounds
- **WHEN** checked code reads `xs[i]` inside `if (std.mem.indexOfScalar(u8, xs, v)) |i|`
- **THEN** zct proves the index in bounds from the table's contract

#### Scenario: Standard library call outside the table
- **WHEN** a checked function calls `std.sort.pdq`
- **THEN** zct reports no error, assumes that the call may write what its arguments reach, and the summary names `std.sort.pdq` as an unchecked call

### Requirement: Calls to unchecked functions
A call from checked code to an unchecked function SHALL return any value of its Zig return type and create no obligation. The summary SHALL count these calls and name the functions. When zct cannot find the function's declaration, or cannot tell the return type without evaluating comptime code, the result SHALL be opaque.

#### Scenario: Unchecked callee
- **WHEN** a checked function calls an unchecked `fn parse(s: []const u8) u32`
- **THEN** zct assumes only that the result is a `u32`, and the summary names `parse` as an unchecked call

### Requirement: Preconditions zct cannot state
A call of a function with a leading `assert` that zct cannot state SHALL count as an unchecked call, with a note that names the function. Its other leading asserts SHALL stay obligations of the caller.

#### Scenario: Precondition that calls a function
- **WHEN** a checked function calls `asciiOnly('a')`, which starts with `assert(isAscii(c))`
- **THEN** zct reports no error, and its summary counts 1 unchecked call

### Requirement: Declared functions that are not checked
A call of a generic function of another file, or of a function declared in the body of another, SHALL keep the function's precondition as an obligation, assume nothing of its result but the type, and count as a call to an unchecked function.

#### Scenario: Generic container of another file
- **WHEN** a checked function calls `xs.at(0)` on a `geometry.List(u8)` whose `at` is a method of what a generic function returns
- **THEN** zct reports no error when the precondition holds, and the summary names `at` as an unchecked call

### Requirement: Method calls
zct SHALL resolve `x.f(...)`, `T.f(...)`, `a.b.f(...)` and `.f(...)` where a type is expected to the function `f` that the container declares, in this file or another, and SHALL pass the receiver `x`, `&x` or `x.*` as Zig does. The call SHALL have the contract of `f`. After a call that may write through its receiver, zct SHALL forget what it knew about the receiver.

#### Scenario: Contract of a method
- **WHEN** a checked function calls `c.above(by)` and `above` starts with `assert(by < 100)`
- **THEN** zct reports the precondition it cannot prove, at the call

#### Scenario: Method that writes through its receiver
- **WHEN** a checked function proves `c.n == 1`, calls `c.bump()`, whose parameter is `*Counter`, and asserts `c.n == 1` again
- **THEN** zct reports that it cannot prove the second assert

### Requirement: Calls from unchecked code
zct SHALL scan every function in the files it is given for calls it can resolve without type inference, `f(...)`, `mod.f(...)` and `Type.f(...)`. A call from unchecked code or a `trusted` body to a checked function with a precondition SHALL be a warning, and the summary SHALL count these calls. Calls from `test` blocks SHALL be exempt.

#### Scenario: Unchecked caller
- **WHEN** an unchecked function calls a checked `get(xs, i)` that has a precondition
- **THEN** zct prints a warning at the call and still exits with status 0 if there are no errors

#### Scenario: Test caller
- **WHEN** a `test` block calls `get(xs, 5)`
- **THEN** zct prints no warning for it

### Requirement: Slice writes keep lengths
After a write through a slice or pointer that is not unique, such as `xs[i] = v` or `p.* = v`, zct SHALL forget what it knew about every value of a type the write may reach, the contents of every slice with the written element type included, and keep every slice's length.

#### Scenario: Claim about contents after an aliased write
- **WHEN** a checked function writes `ys[0] = 1` and then asserts `xs[0] == 7`, which held before the write, and `ys` is a parameter that may alias `xs`
- **THEN** zct reports that it cannot prove the assert

#### Scenario: Length survives a write
- **WHEN** a checked function writes through a slice and then indexes another slice with an index proven in bounds before the write
- **THEN** zct proves the index still in bounds

### Requirement: Soundness gaps are documented
The README SHALL list every known soundness gap: trusted functions, unchecked calls, unchecked operations and the standard library table are assumed correct; calls from unchecked code are warnings, and calls zct cannot see are not checked; a call writes only what its arguments reach; `usize` and `isize` are 64-bit; aliased slice writes forget contents; semantics are single-threaded; floats are opaque; and the translation and checker are not verified.

#### Scenario: README review
- **WHEN** v1 is reviewed for completion
- **THEN** the README names each gap in this requirement, and the summary line counts the gaps that depend on the checked code
