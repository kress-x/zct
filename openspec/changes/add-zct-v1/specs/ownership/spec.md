# Ownership

## Purpose

Catches memory bugs in checked Zig code: leaks, double free, use after free, pointers that outlive their target, and writes into a buffer its owner moved, through linear resources, unique allocations, and borrows with non-lexical lifetimes.

## ADDED Requirements

### Requirement: Resources
A resource SHALL be an allocation from `alloc`, `create` or `dupe` on an allocator that is not an arena, or a value of a type with a `deinit` method. Each resource MUST be used up exactly once on every path out of its scope, error paths included: freed, destroyed, deinitialized, returned, stored into a resource it becomes part of, or passed to a function that takes ownership of it.

#### Scenario: Missing free
- **WHEN** a checked function allocates with `gpa.alloc(u8, n)` and returns without freeing or returning the buffer
- **THEN** zct reports a leak at the return, naming the allocation

#### Scenario: Leak on an error path
- **WHEN** a checked function allocates a buffer, then calls `try parse(buf)` with no `errdefer gpa.free(buf)`, and returns the buffer on success
- **THEN** zct reports a leak on the error path of the `try`

#### Scenario: Container without deinit
- **WHEN** a checked function creates `var list: std.ArrayList(u32) = .empty;` and appends to it with a general-purpose allocator, with no `defer list.deinit(gpa)`
- **THEN** zct reports a leak where `list` goes out of scope

#### Scenario: User type with deinit
- **WHEN** a checked function calls `Parser.init(gpa)` on a type that has a `deinit` method and never calls `deinit` on the result
- **THEN** zct reports a leak

### Requirement: defer and errdefer run on exit paths
zct SHALL apply each `defer` on every path out of its scope, and each `errdefer` on every error path out of its scope, when it counts how resources are used up.

#### Scenario: errdefer covers the error path only
- **WHEN** a function allocates `buf`, writes `errdefer gpa.free(buf);`, may fail with `try`, and returns `buf` on success
- **THEN** zct reports no leak and no double free

### Requirement: No use after a resource is used up
Using a resource after it is used up SHALL be an error. Freeing or deinitializing it twice, reading or writing it after a free, and using a variable after its value was moved SHALL each be reported at the second use.

#### Scenario: Double free
- **WHEN** a checked function frees the same buffer twice on one path
- **THEN** zct reports a double free at the second `free`, with a note at the first

#### Scenario: Use after free
- **WHEN** a checked function reads `buf[0]` after `gpa.free(buf)`
- **THEN** zct reports a use after free at the read

#### Scenario: Copy then deinit both
- **WHEN** a checked function writes `var b = list;` and later calls `deinit` on both `list` and `b`
- **THEN** zct reports a use after move at `list.deinit`, because the copy moved the value into `b`

### Requirement: Specs do not use up resources
Naming a resource in `//@` text or ghost code SHALL NOT use it up.

#### Scenario: Resource in an ensures line
- **WHEN** a function's `ensures` line reads `r.len == n` for a buffer it returns
- **THEN** the caller still owns the returned buffer and must use it up

### Requirement: Ownership at calls and returns
A checked function SHALL take ownership of a parameter when its body uses up that parameter's resource, and SHALL borrow it otherwise. Returning a resource SHALL give it to the caller. Calls to unchecked and `trusted` functions SHALL borrow their arguments, and the summary SHALL count them as ownership trust gaps.

#### Scenario: Callee frees its argument
- **WHEN** checked code passes `buf` to a checked function that frees it, and frees `buf` again afterwards
- **THEN** zct reports a double free at the caller's `free`

#### Scenario: Allocation returned to the caller
- **WHEN** a checked function returns the result of `gpa.dupe(u8, s)`
- **THEN** each checked caller owns the returned slice and must use it up

### Requirement: Unique allocations
A pointer or slice that `alloc`, `create` or `dupe` returns SHALL be unique until it is borrowed into a value that outlives the borrow's statement or stored. A write through a unique slice SHALL keep every fact zct knows about the contents of other slices.

#### Scenario: Write through a fresh buffer
- **WHEN** a checked function knows `xs[0] == 7` for a parameter `xs`, allocates `buf`, writes `buf[0] = 1`, and asserts `xs[0] == 7`
- **THEN** zct proves the assert, because `buf` cannot alias `xs`

### Requirement: Borrows are shared or mutable
`&x`, `xs[a..b]`, `list.items` and a call that borrows its argument SHALL borrow from the owner. A `*const T` or `[]const T` borrow SHALL allow other shared borrows. A `*T` or `[]T` borrow SHALL allow no other borrow of the same owner while it is alive.

#### Scenario: Two mutable borrows
- **WHEN** a checked function holds `const a = buf[0..4];` and `const b = buf[2..6];`, both `[]u8`, and writes through `a` while `b` is still used later
- **THEN** zct reports a conflicting borrow at the write

#### Scenario: Shared borrows together
- **WHEN** a checked function reads through two `[]const u8` slices of the same buffer
- **THEN** zct reports no borrow error

### Requirement: Borrows live until their last use
A borrow SHALL be alive from where it is taken until its last use, as in Rust's non-lexical lifetimes. Mutating, growing, moving, freeing or deinitializing the owner while a borrow is alive SHALL be reported at that operation.

#### Scenario: Pointer into a list that grows
- **WHEN** a checked function takes `const p = &list.items[0];`, appends to `list`, then writes `p.* = 5`
- **THEN** zct reports an error at the append, with a note at the later use of `p`

#### Scenario: Borrow no longer used
- **WHEN** a checked function takes `const first = list.items[0];` by value, then appends to `list`
- **THEN** zct reports no error

### Requirement: Severity of borrow conflicts
A borrow conflict is a change to an owner, growing it included, while a borrow of it that the change ends is still used later. It SHALL be an error, or a warning with `--borrows warning`. Freeing, deinitializing or moving a borrowed owner SHALL stay an error in both cases, and so SHALL every other ownership error.

#### Scenario: Conflict as a warning
- **WHEN** `zct check --borrows warning` runs on a function that appends to `list` while a pointer into `list.items` is still used later
- **THEN** zct reports the conflict as a warning with the same text and notes, and exits with status 0

#### Scenario: Free stays an error
- **WHEN** `zct check --borrows warning` runs on a function that frees `buf` while a slice of it is still used later
- **THEN** zct reports an error at the free and exits with status 1

### Requirement: Ignoring a borrow conflict
`//@ ignore borrow "<reason>"` before a statement SHALL hide the borrow conflicts in that statement, and nothing else. Before a statement with a block, such as an `if` or a loop, it SHALL cover the part before the block only. No option or comment SHALL hide a borrow conflict without a reason.

#### Scenario: Ignored conflict
- **WHEN** `//@ ignore borrow "add() never touches names"` comes before `try self.add(gpa, entry);`, which changes `self` while a slice of `self.names.items` is still used later
- **THEN** zct reports no conflict there

#### Scenario: Next statement
- **WHEN** the statement after the ignored one has a borrow conflict too
- **THEN** zct reports that conflict

#### Scenario: Body of a loop
- **WHEN** the comment comes before a `while` whose body has a borrow conflict
- **THEN** zct reports that conflict

#### Scenario: Use after free
- **WHEN** the comment comes before `gpa.free(buf);` and a slice of `buf` is still used later
- **THEN** zct reports the error at the free

### Requirement: Unused ignore comments
An `ignore` comment that hides no borrow conflict SHALL be a warning, unless zct could not check the function's ownership.

#### Scenario: Conflict fixed since
- **WHEN** a statement after `//@ ignore borrow "..."` has no borrow conflict
- **THEN** zct warns at the comment that it hides nothing

### Requirement: Borrows do not outlive their owner
A function SHALL NOT return, or store into a value that outlives it, a pointer or slice that borrows from one of its locals.

#### Scenario: Pointer to a local returned
- **WHEN** a checked function declares `var buf: [16]u8 = undefined;` and returns `buf[0..n]`
- **THEN** zct reports that the returned slice outlives `buf`

### Requirement: Returned borrows name their source
A returned pointer or slice that is not a resource SHALL borrow from the one parameter it can come from. When several parameters qualify, `//@ ensures |r| borrows(r, p)` SHALL say which, and zct SHALL prove it. `borrows` SHALL be a built-in spec function.

#### Scenario: Ambiguous source
- **WHEN** a checked function takes two slices `a` and `b` and returns a slice of one of them with no `borrows` line
- **THEN** zct reports an error asking for `//@ ensures |r| borrows(r, a)` or `b`

#### Scenario: Caller keeps the source alive
- **WHEN** a checked caller gets `r` from `longest(a, b)` with `//@ ensures |r| borrows(r, a)`, then frees `a` while `r` is still used
- **THEN** zct reports an error at the free

### Requirement: Arenas are regions
An allocation from an arena allocator SHALL need no free and SHALL borrow from the arena. Deinitializing the arena SHALL end every such borrow, so any later use of one SHALL be an error.

#### Scenario: Arena allocation without free
- **WHEN** a checked function allocates from `arena.allocator()` and never frees the allocation before `arena.deinit()`
- **THEN** zct reports no leak

#### Scenario: Use after arena deinit
- **WHEN** a checked function reads an arena allocation after `arena.deinit()`
- **THEN** zct reports a use after free at the read

### Requirement: Structs that hold borrows
A field of a type with a `deinit` method SHALL own its value when that `deinit` uses the field up. Every other pointer or slice field SHALL hold a borrow, and a struct value SHALL borrow from the owner of each of those fields while code may still use that field. The fields of one struct MAY borrow from different owners.

#### Scenario: Tokenizer over its source
- **WHEN** checked code builds a `Tokenizer` whose `source: []const u8` field holds a slice of `text`, then frees `text` while the tokenizer is still used
- **THEN** zct reports an error at the free

#### Scenario: Two owners
- **WHEN** checked code builds a struct whose two slice fields borrow from `a` and from `b`, frees `b`, and then uses only the field that borrows from `a`
- **THEN** zct reports no error, and reports one at the free of `b` if the other field is used later

#### Scenario: Owned buffer field
- **WHEN** a type's `deinit` frees its `data: []u8` field, and checked code stores a fresh allocation in `data`
- **THEN** zct treats `data` as owned by the struct, and frees through `deinit` count as using it up

### Requirement: Shapes outside the discipline
Storing a pointer where what it points at leads back to it, as parent pointers, cycles and intrusive lists do, `@ptrCast`, and an index into or the address of a many-item pointer `[*]T` SHALL be rejected in checked functions and accepted only inside `trusted` functions.

#### Scenario: Parent pointer
- **WHEN** a checked function stores a pointer to a node into one of that node's children
- **THEN** zct reports an error that suggests a `trusted` function
