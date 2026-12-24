# Spec Delta

## ADDED Requirements

### Requirement: Errors around an unread construct
An unsupported construct in a checked function SHALL end only the paths that reach it. zct SHALL still report each obligation it cannot prove before the construct and on paths that do not reach it, and each other unsupported construct on such paths, each once. It SHALL report no ownership or borrow error in such a function.

#### Scenario: Error before the construct
- **WHEN** a checked function reads `xs[3]` with nothing known of `xs.len`, and a later line uses inline assembly
- **THEN** zct reports the index as out of bounds and the inline assembly

#### Scenario: Error on another path
- **WHEN** one branch of an `if` uses inline assembly and returns, and the other reads `xs[3]` with nothing known of `xs.len`
- **THEN** zct reports the index as out of bounds and the inline assembly

#### Scenario: Error after the construct
- **WHEN** a checked function uses inline assembly, and then reads `xs[3]` on the same path
- **THEN** zct reports the inline assembly, and nothing about the index

### Requirement: Limit on functions with an unread construct
In a function with an unsupported construct, zct SHALL stop after 2,000 statements, counting a statement again on each path that reaches it, and SHALL say so in one note that names the function.

#### Scenario: Function with many paths
- **WHEN** a checked function uses inline assembly on its first path, and its other paths have 4,000 statements
- **THEN** zct reports the inline assembly, notes that it checked only the first 2,000 statements, and reports nothing about the last ones

### Requirement: Place of an error in another file's default
An unsupported construct in the default value of a field that another file declares SHALL be reported at the statement of the checked function that uses the default.

#### Scenario: Default from an import
- **WHEN** a checked function writes `.{ .width = 2 }` for a struct of an imported file whose other field defaults to an `f32` of `1`
- **THEN** zct reports the error at that statement, in the function's own file

### Requirement: Results of searches
The standard library table SHALL also hold `std.mem.findScalar`, `findScalarPos`, `findScalarLast`, `find` and `findPos`, and the older names that Zig keeps for them. Checked code SHALL know that an index found is in bounds and not before the start position, and that a match found fits in the slice after that index. An empty part SHALL count as found at any start position, also past the end, as Zig does.

#### Scenario: Skip a separator
- **WHEN** checked code reads `s[i + 1 ..]` inside `if (std.mem.findScalar(u8, s, ':')) |i|`
- **THEN** zct reports no error

#### Scenario: Read past a separator
- **WHEN** checked code reads `s[i + 1]` in the same place
- **THEN** zct reports the index as out of bounds

#### Scenario: Between two positions
- **WHEN** checked code reads `s[from..end]` inside `if (std.mem.findScalarPos(u8, s, from, ',')) |end|`
- **THEN** zct reports no error

#### Scenario: Empty part past the end
- **WHEN** checked code reads `s[at..]` inside `if (std.mem.findPos(u8, s, from, part)) |at|`, with nothing known of `from` and `part`
- **THEN** zct reports the slice as out of bounds

### Requirement: Results of prefixes and trims
The table SHALL also hold `std.mem.startsWith`, `endsWith`, `trim`, `trimStart` and `trimEnd`. Checked code SHALL know that a slice is at least as long as a prefix or suffix it has, and that a trimmed slice is at most as long as before and borrows from the slice it was cut from.

#### Scenario: Cut a prefix
- **WHEN** checked code reads `s[5..]` inside `if (std.mem.startsWith(u8, s, "name="))`
- **THEN** zct reports no error

#### Scenario: Cut more than the prefix
- **WHEN** checked code reads `s[6..]` in the same place
- **THEN** zct reports the slice as out of bounds

#### Scenario: Trimmed after free
- **WHEN** checked code frees `buf` and then reads the result of `std.mem.trim(u8, buf, " ")`
- **THEN** zct reports that `buf` is freed while the result still borrows from it
