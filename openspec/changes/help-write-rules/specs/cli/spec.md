# Spec Delta

## ADDED Requirements

### Requirement: zct suggest
`zct suggest <paths...>` SHALL accept the paths and options of `zct check`, except `--expect-digest`, and print the suggestions for the code in those files, then one line with the number of suggestions and of errors without one. It SHALL exit with status 0 when it could check the files, whether or not it found a suggestion, and 2 when it cannot run. It SHALL print the errors of a file that does not parse, and go on with the others.

#### Scenario: Suggestions for a directory
- **WHEN** a user runs `zct suggest src`
- **THEN** zct prints a suggestion for each error it found one for, in source order, and a last line such as `zct: 3 suggestions, 9 errors without one`

#### Scenario: Nothing to suggest
- **WHEN** `zct check src` reports no error
- **THEN** `zct suggest src` prints only its last line and exits with status 0

#### Scenario: Same for every number of threads
- **WHEN** `zct suggest --jobs 1 src` and `zct suggest src` run on the same files
- **THEN** both print the same
