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

### Requirement: Results of searches and trims
The standard library table SHALL also hold `std.mem.startsWith`, `endsWith`, `findScalar`, `findScalarPos`, `findScalarLast`, `find`, `findPos`, `trim`, `trimStart` and `trimEnd`, and the older names that Zig keeps for them. Checked code SHALL know from them that an index found is in bounds, that a match found fits in the slice after that index, that a slice is at least as long as a prefix or suffix it has, and that a trimmed slice is at most as long as before.

#### Scenario: Skip a separator
- **WHEN** checked code reads `s[i + 1 ..]` inside `if (std.mem.findScalar(u8, s, ':')) |i|`
- **THEN** zct reports no error

#### Scenario: Read past a separator
- **WHEN** checked code reads `s[i + 1]` in the same place
- **THEN** zct reports the index as out of bounds

#### Scenario: Cut a prefix
- **WHEN** checked code reads `s[5..]` inside `if (std.mem.startsWith(u8, s, "name="))`
- **THEN** zct reports no error

#### Scenario: Cut more than the prefix
- **WHEN** checked code reads `s[6..]` in the same place
- **THEN** zct reports the slice as out of bounds
