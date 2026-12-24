# Spec Delta

## MODIFIED Requirements

### Requirement: Setting the borrow rule
`zct check --borrows <level>` SHALL report borrow conflicts at that level: `error`, `warning`, or `all`, which also reports changes that do not end the borrowed memory. Without the option the level SHALL be `error`. Any other level SHALL be a bad argument.

#### Scenario: Default
- **WHEN** `zct check src` finds one borrow conflict and nothing else
- **THEN** it reports an error and exits with status 1

#### Scenario: Unknown level
- **WHEN** a user runs `zct check --borrows off src`
- **THEN** zct prints an error that names `error`, `warning` and `all`, and exits with status 2
