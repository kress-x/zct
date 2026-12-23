# Spec Delta

## MODIFIED Requirements

### Requirement: A block attaches to the next token
A block of consecutive `//@` lines SHALL apply to the first Zig token after it. `check` SHALL be accepted at the top of a file; `check`, `ensures`, `decreases`, `trusted`, `law`, `lemma` and `spec` before `fn`, in any order with `///` doc comments; `invariant` and `decreases` before `while` or `for`; `invariant` before a `const` declaration of a struct, in any order with `///` doc comments; and `ignore` and ghost code where a statement may go.

#### Scenario: Block before a function
- **WHEN** an `ensures` line sits between a `///` doc comment and `fn`
- **THEN** it applies to that function

#### Scenario: Block before a struct
- **WHEN** an `invariant` line sits between a `///` doc comment and `pub const Stack = struct {`
- **THEN** it applies to that struct

#### Scenario: Word in the wrong place
- **WHEN** an `invariant` line comes before a `fn` instead of a loop or a struct
- **THEN** zct reports an error at that line
