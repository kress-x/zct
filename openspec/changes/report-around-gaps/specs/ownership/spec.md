# Spec Delta

## ADDED Requirements

### Requirement: Values inside an allocation
Deinitializing a value that a pointer from `create` points at SHALL use up the value and not the allocation, which MUST still be destroyed. Destroying the allocation after that SHALL be no error.

#### Scenario: Arena on the heap
- **WHEN** a checked function gets `p` from `gpa.create(std.heap.ArenaAllocator)`, initializes `p.*`, and runs `p.deinit();` and then `gpa.destroy(p);`
- **THEN** zct reports no error

#### Scenario: Allocation left behind
- **WHEN** the same function runs `p.deinit();` alone
- **THEN** zct reports that `p` leaks

#### Scenario: Destroyed twice
- **WHEN** the same function runs `gpa.destroy(p);` twice
- **THEN** zct reports a double free

### Requirement: Errors named through their set
Returning an error by a name in its error set, such as `return ReadError.InvalidData;`, SHALL be an error path out of the function, as `return error.InvalidData;` is.

#### Scenario: errdefer runs
- **WHEN** a function allocates `b`, writes `errdefer gpa.free(b);`, and returns `ReadError.InvalidData` on one path and `b` on the other
- **THEN** zct reports no error

#### Scenario: No errdefer
- **WHEN** the same function has no `errdefer`
- **THEN** zct reports that `b` leaks on the path that fails
