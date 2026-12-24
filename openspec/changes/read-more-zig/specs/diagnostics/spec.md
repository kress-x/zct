# Spec Delta

## ADDED Requirements

### Requirement: Casts on trust are named
Before the summary line, zct SHALL print one note per `ignore cast` comment that covers a cast, at the comment, with its reason, and the summary line SHALL count them when there are any.

#### Scenario: Listing a cast
- **WHEN** `zct check src` runs on code with one such comment
- **THEN** zct prints a note at it that holds the reason, and the summary line has `1 trusted cast`
