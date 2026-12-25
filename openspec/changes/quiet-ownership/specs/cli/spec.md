# Spec Delta

## ADDED Requirements

### Requirement: Setting what doubts do
`zct check --doubts <level>` SHALL say what a doubt does: `count` only counts it in the summary line, `note` also prints it as a note at its place, and `error` reports it as an error. Without the option the level SHALL be `count`. Any other level SHALL be a bad argument.

#### Scenario: Default
- **WHEN** `zct check src` finds one doubt and nothing else
- **THEN** its summary line counts `1 doubt`, it prints no message at the doubt, and it exits with status 0

#### Scenario: Listed
- **WHEN** `zct check --doubts note src` finds one doubt and nothing else
- **THEN** it prints the doubt as a note at its place and exits with status 0

#### Scenario: Strict
- **WHEN** `zct check --doubts error src` finds one doubt
- **THEN** it reports it as an error and exits with status 1

#### Scenario: Unknown level
- **WHEN** a user runs `zct check --doubts off src`
- **THEN** zct prints an error that names `count`, `note` and `error`, and exits with status 2
