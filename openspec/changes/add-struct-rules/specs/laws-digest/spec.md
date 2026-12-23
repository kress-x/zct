# Spec Delta

## ADDED Requirements

### Requirement: Struct rules in the digest
The laws digest SHALL cover each `invariant` of a struct with the struct's name, and `zct laws` SHALL print them.

#### Scenario: Weaker rule
- **WHEN** an agent changes `s.len < s.buf.len` to `s.len <= s.buf.len` in a struct's rule
- **THEN** the digest changes

#### Scenario: Loop invariant
- **WHEN** an agent changes the `invariant` of a loop in a private function
- **THEN** the digest stays the same
