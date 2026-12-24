# Spec Delta

## ADDED Requirements

### Requirement: Borrows inside literals
A struct or union literal SHALL borrow from everything its fields borrow from, at any depth. Memory that such a literal is assigned to, or that a callee may keep it in, SHALL hold those borrows as if code had stored each field alone.

#### Scenario: Literal appended to a list
- **WHEN** a checked function appends `.{ .windows = windows.items }` to a list its caller gave, and a `defer` deinitializes `windows`
- **THEN** zct reports that `windows` is deinitialized while the list still borrows from it

#### Scenario: Literal assigned through a pointer
- **WHEN** a checked function runs `out.* = .{ .windows = windows.items };` and then deinitializes `windows`
- **THEN** zct reports the borrow that `out` still holds

#### Scenario: Borrow from something that lives on
- **WHEN** the literal's field borrows from a field of the caller's `self` that nothing deinitializes
- **THEN** zct reports nothing

### Requirement: Arenas handed over through their state
Storing the `state` of an `ArenaAllocator` in memory that outlives the function, or returning it, SHALL hand the arena over, in a `defer` as well. Until then the function SHALL own the arena.

#### Scenario: State returned
- **WHEN** a checked function makes an arena and returns a struct with `.arena = arena.state`
- **THEN** zct reports no leak at that return

#### Scenario: Error before the state is stored
- **WHEN** a `try` between making the arena and storing its state may fail, and no `errdefer` deinitializes the arena
- **THEN** zct reports a leak at the `try`

#### Scenario: Literal that is not finished
- **WHEN** a checked function runs `return .{ .arena = arena.state, .text = try gpa.dupe(u8, "x") };` with an `errdefer arena.deinit();` before
- **THEN** zct reports nothing, since the arena is still the function's if the `try` fails

#### Scenario: State saved in a defer
- **WHEN** a checked function runs `var arena = self.arena.promote(gpa); defer self.arena = arena.state;`
- **THEN** zct reports no leak of `arena`
