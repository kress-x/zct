# Spec Delta

## ADDED Requirements

### Requirement: Copies that must not overlap
`@memcpy(a, b)` SHALL need a proof that `a` and `b` share no memory: they come from different locals or allocations, or are parts of the same slice with bounds that do not meet. Where zct cannot tell whether two parameters share memory, it SHALL count an unchecked operation instead of an error.

#### Scenario: Parts that meet
- **WHEN** a checked function runs `@memcpy(xs[0..3], xs[1..4]);`
- **THEN** zct reports that the two may overlap

#### Scenario: Halves
- **WHEN** a checked function runs `@memcpy(xs[0..n], xs[n .. 2 * n]);`
- **THEN** zct reports nothing about an overlap

#### Scenario: New buffer
- **WHEN** a checked function copies its parameter into a buffer it has just allocated
- **THEN** zct reports nothing about an overlap
