# Spec Delta

## ADDED Requirements

### Requirement: Doubts in the summary line
The summary line SHALL give the number of doubts when there are any. When doubts are only counted, it SHALL name the option that lists them.

#### Scenario: One doubt
- **WHEN** `zct check src` finds one doubt
- **THEN** the summary line holds `1 doubt (list with --doubts note)`

#### Scenario: Doubts listed
- **WHEN** `zct check --doubts note src` finds one doubt
- **THEN** the summary line holds `1 doubt` and does not name the option
