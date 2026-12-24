# Spec Delta

## MODIFIED Requirements

### Requirement: Soundness gaps are documented
The README SHALL list every known soundness gap: trusted functions, unchecked calls, unchecked operations and the standard library table are assumed correct; calls from unchecked code are warnings, and calls zct cannot see are not checked; a call writes only what its arguments reach; `usize` and `isize` are 64-bit; aliased slice writes forget contents; threads that code outside of the checked files starts are not seen, and neither is the order of atomic operations; floats are opaque; and the translation and checker are not verified.

#### Scenario: README review
- **WHEN** v1 is reviewed for completion
- **THEN** the README names each gap in this requirement, and the summary line counts the gaps that depend on the checked code
