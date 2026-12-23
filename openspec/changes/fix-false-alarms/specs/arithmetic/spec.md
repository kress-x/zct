# Spec Delta

## MODIFIED Requirements

### Requirement: Sound decision for linear integer arithmetic
zct SHALL decide obligations over linear integer arithmetic, treating any other subterm, such as a call that does not unfold, as an opaque atom. Products of variables SHALL also follow the requirement on products. zct MUST NOT report an obligation as proven unless it follows from the facts in scope.

#### Scenario: Linear fact chain
- **WHEN** the facts are `i < j` and `j <= xs.len` and the obligation is `i < xs.len`
- **THEN** zct proves it

#### Scenario: Non-linear term as an atom
- **WHEN** the facts include `a * b <= 100` and the obligation is `a * b + 1 <= 101`
- **THEN** zct proves it, treating `a * b` as one atom

### Requirement: Only related facts are used
The procedure SHALL receive only the facts that share a variable with the obligation, directly or through other facts, so unrelated facts in scope do not slow it down or make it give up. An obligation with no variables, such as a path that must be impossible, SHALL be tried against each group of facts that share variables, directly or through other facts, one group at a time. An obligation that the related facts do not prove SHALL still hold when other facts in scope contradict each other, as the requirement on impossible paths says.

#### Scenario: Unrelated facts in a long function
- **WHEN** a function has many facts about variables that never meet the variables of an obligation, and those facts do not contradict each other
- **THEN** zct proves or rejects that obligation exactly as it would without those facts

#### Scenario: Impossible path
- **WHEN** `unreachable` stands on a path whose facts contradict each other, and the function has many facts about other variables
- **THEN** zct proves the path impossible exactly as it would without those other facts

## ADDED Requirements

### Requirement: Products of variables
zct SHALL use what the facts say about the factors of a product to prove an obligation about it: that the product of two values that are at least 0 is at least 0, for values that are sums and differences too. The order of the factors and the way a product is written out SHALL make no difference. When this does not prove an obligation, zct SHALL report it as unproven, not as given up, unless it gave up for another reason.

#### Scenario: Two small integers in a wider type
- **WHEN** a checked function returns `@as(u32, a) * b` for two `u16` parameters
- **THEN** zct reports no error

#### Scenario: One factor too wide
- **WHEN** a checked function returns `@as(u32, a) * b` for a `u16` and a `u32` parameter
- **THEN** zct reports the overflow

#### Scenario: Index in a grid
- **WHEN** `px.len == h * w`, `w` and `h` are at most 4096, `x < w` and `y < h`, and the code reads `px[y * w + x]`
- **THEN** zct reports no error

#### Scenario: Row and column swapped
- **WHEN** the same code reads `px[y * h + x]`
- **THEN** zct reports the index as out of bounds

### Requirement: Impossible paths
zct SHALL report no unproven obligation at a place that no run reaches because the tests and facts before it contradict each other, even when they say nothing about the obligation. Only facts that hold count: an obligation that was itself reported as unproven SHALL NOT make a later place impossible, except an `assert`, after which the code runs only if its condition held.

#### Scenario: Contradicting tests on another variable
- **WHEN** `return b + 1` stands under `if (a > 3)` and `if (a < 2)`, with nothing known of the `u8` `b`
- **THEN** zct reports no error there

#### Scenario: Tests that one value passes
- **WHEN** `return b + 1` stands under `if (a > 3)` and `if (a < 5)`
- **THEN** zct reports the overflow

#### Scenario: An unproven index
- **WHEN** an index is reported as out of bounds because the facts say it is, and a later line overflows
- **THEN** zct reports both
