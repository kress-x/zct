# Spec Delta

## ADDED Requirements

### Requirement: Shared types
`//@ shared` before a `const` that names a struct SHALL mark the type as used by several threads. Before anything else it SHALL be an error.

#### Scenario: Wrong place
- **WHEN** `//@ shared` comes before a function
- **THEN** zct reports an error that says it takes a struct
