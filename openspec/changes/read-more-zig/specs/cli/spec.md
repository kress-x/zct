# Spec Delta

## ADDED Requirements

### Requirement: Choosing the target
`zct check --target <triple>` SHALL check the code as Zig would build it for that target, in Zig's own form such as `x86_64-linux-gnu`. Without the option, the target SHALL be the machine zct runs on. A triple that Zig does not know SHALL be a bad argument.

#### Scenario: Code for another system
- **WHEN** a user on macOS runs `zct check --target x86_64-linux src`
- **THEN** zct checks the branches for Linux

#### Scenario: Unknown target
- **WHEN** a user runs `zct check --target toaster src`
- **THEN** zct prints an error that names the option and exits with status 2
