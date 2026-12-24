# Spec Delta

## ADDED Requirements

### Requirement: Reads of undefined memory
In a checked function, a read of a local, or of a field of one, that some path reaches while it is still `undefined` SHALL be an error at the read, with a note at the declaration or the assignment that made it undefined. zct SHALL report each place once, at its first such read on a path.

#### Scenario: Set on one path only
- **WHEN** a checked function runs `var x: u32 = undefined; if (c) x = 1; return x;`
- **THEN** zct reports that `x` may be undefined at the `return`

#### Scenario: Set on every path
- **WHEN** both branches of an `if` assign `x` before the read
- **THEN** zct reports nothing

#### Scenario: One field missing
- **WHEN** a checked function declares `var p: P = undefined;`, assigns `p.a`, and reads `p.b`
- **THEN** zct reports that `p.b` may be undefined

#### Scenario: Made undefined again
- **WHEN** a checked function runs `self.* = undefined;` and then reads `self.len`
- **THEN** zct reports the read

### Requirement: What does not read
The length of an array, `@TypeOf`, `@sizeOf`, taking an address, slicing, and a loop over an array that captures no item SHALL NOT count as reads of its contents.

#### Scenario: Length of an array in an undefined struct
- **WHEN** a checked function declares `var r: Notice = undefined;` and passes `r.title.len` and `&r.title` to a call
- **THEN** zct reports nothing

### Requirement: Memory handed to a call
Memory whose address or slice a call gets SHALL count as written after it. The README SHALL name this as a known gap.

#### Scenario: Buffer filled by a reader
- **WHEN** a checked function declares `var buf: [64]u8 = undefined;`, calls `const n = try r.read(&buf);` and reads `buf[0]`
- **THEN** zct reports nothing about undefined memory

### Requirement: Arrays
An array SHALL count as written once code writes an element at an index that is no constant, writes through a slice of it, or writes elements in a loop. While code wrote only elements at constant indexes, the others SHALL stay undefined.

#### Scenario: Another element
- **WHEN** a checked function runs `var buf: [4]u8 = undefined; buf[0] = 1; return buf[1];`
- **THEN** zct reports that `buf[1]` may be undefined

#### Scenario: Array filled by a loop
- **WHEN** a loop writes `result[i]` for each `i` and the function then returns `result`
- **THEN** zct reports nothing

### Requirement: Locals set in a loop
A local other than an array that only the body of a loop sets SHALL count as undefined after the loop, unless each iteration sets it and zct proves that the loop runs at least once.

#### Scenario: Search that finds nothing
- **WHEN** a checked function runs `var i: usize = undefined; for (xs, 0..) |x, k| if (x == y) { i = k; break; };` and then reads `i`
- **THEN** zct reports that `i` may be undefined

#### Scenario: Loop that runs
- **WHEN** each iteration over `xs` sets `last`, and the function returned before if `xs.len == 0`
- **THEN** zct reports nothing at a read of `last` after the loop

### Requirement: New allocations
Memory from `alloc` or `create` SHALL count as undefined until the function writes it or hands it to a call, for as long as only one local names it.

#### Scenario: Read of a new buffer
- **WHEN** a checked function reads `b[2]` right after `const b = try gpa.alloc(u8, 4);`
- **THEN** zct reports that `b[2]` may be undefined

#### Scenario: Field of a new object
- **WHEN** a checked function runs `const p = try gpa.create(P); p.a = 1;` and reads `p.b`
- **THEN** zct reports that `p.b` may be undefined
