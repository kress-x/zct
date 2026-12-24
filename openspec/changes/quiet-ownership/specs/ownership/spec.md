# Spec Delta

## ADDED Requirements

### Requirement: Changes that end a borrow
A change to an owner SHALL end a borrow of it only if it may free, move or resize the memory that the borrow points into, or give another variant or `null` to the union or optional it points into. Without `--borrows all`, zct SHALL report a borrow conflict only for such a change.

#### Scenario: List that grows
- **WHEN** a checked function takes `const p = &list.items[0];`, appends to `list`, and then writes `p.* = 5`
- **THEN** zct reports the conflict at the append

#### Scenario: Another field
- **WHEN** a checked function takes `const pool = &self.pool;`, calls a method of `self` that only sets `self.full`, and then uses `pool`
- **THEN** zct reports nothing

#### Scenario: Bytes in place
- **WHEN** a checked function holds two slices of `line`, copies bytes within `line`, and then reads one of the slices
- **THEN** zct reports nothing

#### Scenario: Payload of an optional
- **WHEN** a checked function takes `const c = &self.chunk.?;`, calls a method that sets `self.chunk = null`, and then uses `c`
- **THEN** zct reports the conflict at the call

### Requirement: Functions that are not checked
Where zct has the source of a function it does not check, one of the standard library included, it SHALL work out what the function frees, keeps, changes and returns, and report no error inside it. Where it cannot, because the source is missing or has a construct it cannot read, the call SHALL stay an ownership trust gap.

#### Scenario: Reader of a slice
- **WHEN** checked code passes a mutable slice to a function that zct does not check and that only reads it, while another slice of the same buffer is still used
- **THEN** zct reports no conflict and counts no ownership gap for the call

#### Scenario: Function that frees
- **WHEN** a function that zct does not check frees its argument, and checked code frees it again
- **THEN** zct reports a double free at the second free

### Requirement: Arenas behind parameters
An `Allocator` parameter SHALL count as an arena if checked code calls the function and each call that zct sees passes the allocator of an arena, directly or through such a parameter. The allocator of a `std.Build` SHALL count as an arena. A parameter whose name contains `arena` SHALL count as one only if no call that zct sees passes another allocator.

#### Scenario: Every caller has an arena
- **WHEN** a checked function `list(alloc)` never frees what it allocates, and its only caller passes `arena.allocator()`
- **THEN** zct reports no leak

#### Scenario: One caller without
- **WHEN** a second checked caller passes a general-purpose allocator
- **THEN** zct reports the leak, with a note at that call

#### Scenario: Arena in name only
- **WHEN** a parameter is called `arena`, and a checked caller passes a general-purpose allocator
- **THEN** zct reports a leak of what the function does not free

### Requirement: Values not handed over yet
A value that a field of a literal or the result of a block names SHALL stay the function's until the whole literal or block has its value.

#### Scenario: Later field fails
- **WHEN** a checked function has `errdefer c.deinit(gpa);` and returns `.{ .collection = c, .discover = try discover() }`
- **THEN** zct reports nothing

#### Scenario: Result of a block
- **WHEN** a checked function runs `const loading = blk: { break :blk try Loading.init(gpa); };` and deinitializes `loading` on every path
- **THEN** zct reports no leak at the `break`

### Requirement: Copied handles
A value of type `Allocator` or `Io`, and a value that holds no pointer, SHALL borrow nothing from the place it was read from.

#### Scenario: Allocator kept in the object
- **WHEN** a checked function runs `const gpa = parser.gpa; parser.deinit(); gpa.destroy(parser);`
- **THEN** zct reports nothing

## MODIFIED Requirements

### Requirement: Severity of borrow conflicts
A borrow conflict is a change to an owner, growing it included, while a borrow of it that the change ends is still used later. It SHALL be an error, or a warning with `--borrows warning`. With `--borrows all`, every change to an owner through another name SHALL end its borrows, and each conflict SHALL be an error. Freeing, deinitializing or moving a borrowed owner SHALL stay an error in each case, and so SHALL every other ownership error.

#### Scenario: Conflict as a warning
- **WHEN** `zct check --borrows warning` runs on a function that appends to `list` while a pointer into `list.items` is still used later
- **THEN** zct reports the conflict as a warning with the same text and notes, and exits with status 0

#### Scenario: Free stays an error
- **WHEN** `zct check --borrows warning` runs on a function that frees `buf` while a slice of it is still used later
- **THEN** zct reports an error at the free and exits with status 1

#### Scenario: Every change
- **WHEN** `zct check --borrows all` runs on a function that calls a method which sets `self.full` while `&self.pool` is still used later
- **THEN** zct reports a conflict at the call
