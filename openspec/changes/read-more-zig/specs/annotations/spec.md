# Spec Delta

## ADDED Requirements

### Requirement: Ignoring a cast
`//@ ignore cast "<reason>"` before a statement SHALL take the pointer casts in that statement on trust, and nothing else. It SHALL cover the same part of a statement as `ignore borrow`. Without a reason it SHALL be an error, and with no pointer cast to cover a warning.

#### Scenario: No reason
- **WHEN** a file has `//@ ignore cast` without a reason
- **THEN** zct reports an error that asks for one

#### Scenario: Cast gone since
- **WHEN** the statement after the comment has no pointer cast
- **THEN** zct warns that the comment covers nothing
