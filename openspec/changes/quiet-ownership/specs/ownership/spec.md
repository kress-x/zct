# Spec Delta

## ADDED Requirements

### Requirement: What ends a borrow
A borrow SHALL end with what its pointer or slice points at. That is when a change may free or move the memory, take the item it points at out of its container, fill again the buffer it is a part of, or give another value to the union or optional whose payload it points into. A change that does none of these SHALL be no borrow conflict.

#### Scenario: List that grows
- **WHEN** a checked function takes `const p = &list.items[0];`, appends to `list`, and then writes `p.* = 5`
- **THEN** zct reports the conflict at the append

#### Scenario: Item removed
- **WHEN** a checked function takes `const first = &list.items[0];`, calls `list.orderedRemove(0)`, and then reads `first.id`
- **THEN** zct reports the conflict at the removal

#### Scenario: Map value removed
- **WHEN** a checked function takes `const p = map.getPtr(1).?;`, calls `map.remove(1)`, and then reads `p.*`
- **THEN** zct reports the conflict at the removal

#### Scenario: Reader that goes on
- **WHEN** a checked function takes `const a = try r.take(4);` from a `*std.Io.Reader`, calls `r.take(4)` again, and then reads `a[0]`
- **THEN** zct reports the conflict at the second `take`

#### Scenario: Buffer filled twice
- **WHEN** a checked function takes `const a = try std.fmt.bufPrint(&buf, "{d}", .{x});`, prints into `buf` again, and then reads `a`
- **THEN** zct reports the conflict at the second print

#### Scenario: Payload of an optional
- **WHEN** a checked function takes `const c = &self.chunk.?;`, calls a method that sets `self.chunk = null`, and then uses `c`
- **THEN** zct reports the conflict at the call

#### Scenario: Another field
- **WHEN** a checked function takes `const pool = &self.pool;`, calls a method of `self` that only sets `self.full`, and then uses `pool`
- **THEN** zct reports nothing

#### Scenario: Same place through another name
- **WHEN** a checked function takes `const p = &self.n;`, sets `self.n = 4`, and then reads `p.*`
- **THEN** zct reports nothing

#### Scenario: Pointer to the container
- **WHEN** a checked function takes `const l = &self.list;`, appends to `self.list`, and then uses `l`
- **THEN** zct reports nothing

#### Scenario: Pointer out of a block
- **WHEN** a checked function takes the value of a block that gives a slice of an array declared in that block, and then reads the slice
- **THEN** zct reports that the array ends while the slice still points into it

#### Scenario: Method of a returned value
- **WHEN** a checked function takes `const cells = makeRow().all();`, where `all` gives a slice of the row, and then reads `cells` in the same block
- **THEN** zct reports nothing

### Requirement: Doubts
Where zct cannot tell whether a change ends a borrow that is still used, it SHALL count a doubt instead of reporting an error or staying silent. A change of unknown effect SHALL be a doubt, and so SHALL elements of a slice that change in place, all at once or in a callee, while another slice of them is still used. `//@ ignore borrow "<reason>"` SHALL hide a doubt as it hides a conflict.

#### Scenario: Function without source
- **WHEN** a checked function holds a slice of `list.items`, passes `&list` to a function of a module that zct does not have, and then uses the slice
- **THEN** zct counts a doubt at the call

#### Scenario: Bytes in place
- **WHEN** a checked function holds two slices of `line`, moves bytes within `line` with `@memmove`, and then reads one of the slices
- **THEN** zct counts a doubt at the `@memmove`

#### Scenario: Doubt settled
- **WHEN** `//@ ignore borrow "sort() moves nothing here"` comes before a statement that has one doubt
- **THEN** zct counts no doubt there, and counts an ignored borrow conflict

### Requirement: Owners named by a tag
A function that uses up a parameter on some paths only SHALL be a doubt if a part of that parameter decides which, since its caller can know that part too, and SHALL stay an error otherwise.

#### Scenario: Tag that says who owns it
- **WHEN** a checked function frees `buffer.data` only in the prong `.heap` of `switch (buffer.kind)`
- **THEN** zct counts a doubt at the function and reports no error

#### Scenario: Other condition
- **WHEN** a checked function frees its parameter `buf` only if another parameter `done` is true
- **THEN** zct reports the error it reports today

### Requirement: Functions that are not checked
Where zct has the source of a function it does not check, one of the standard library included, it SHALL work out whether the function may end what each argument leads to, and report no error inside it. Where it cannot, because the source is missing or has a construct it cannot read, a borrow that is still used after the call SHALL be a doubt. So SHALL a conflict with what such a function returns, if the types of its result and an argument allow the one to point into the other.

#### Scenario: Reader of a slice
- **WHEN** checked code passes a mutable slice to a function that zct does not check and that only reads it, while another slice of the same buffer is still used
- **THEN** zct reports no conflict and counts no doubt

#### Scenario: Function that frees
- **WHEN** a function that zct does not check frees its argument, and checked code reads a slice of it after the call
- **THEN** zct reports the conflict at the call

Such a function keeps an argument in what another one leads to only if its source says so, or, where zct cannot read it, if it may.

#### Scenario: Struct that is read
- **WHEN** a checked function returns the struct that an unchecked one read from a local reader, and the struct holds no pointer
- **THEN** zct reports nothing

#### Scenario: Memory that a callee keeps
- **WHEN** checked code allocates `name` and calls an unchecked method that stores `name` in its receiver
- **THEN** zct reports no leak of `name`

#### Scenario: Result that may point into the argument
- **WHEN** checked code passes `p` to an `extern` function from `*Item` to `*Item`, destroys `p`, and then reads the result
- **THEN** zct counts a doubt at the `destroy`

### Requirement: Arenas behind parameters
An `Allocator` parameter SHALL count as an arena if checked code calls the function and each call that zct sees passes the allocator of an arena, directly or through such a parameter. The allocator of a `std.Build` SHALL count as an arena. A parameter whose name contains `arena` SHALL count as one only if no call that zct sees passes a general-purpose allocator.

#### Scenario: Every caller has an arena
- **WHEN** a checked function `list(alloc)` never frees what it allocates, and its only caller passes `arena.allocator()`
- **THEN** zct reports no leak

#### Scenario: One caller without
- **WHEN** a second checked caller passes a general-purpose allocator
- **THEN** zct reports the leak, with a note at that call

#### Scenario: Arena in name only
- **WHEN** a parameter is called `arena`, and a checked caller passes a general-purpose allocator
- **THEN** zct reports a leak of what the function does not free

### Requirement: Calls zct cannot read
A call in a checked function that zct cannot read in full SHALL count when zct looks for arenas. An argument whose source zct cannot tell SHALL count as no arena's allocator.

#### Scenario: Caller that zct cannot read
- **WHEN** a checked function that uses a construct zct does not support passes `list` a general-purpose allocator after it
- **THEN** zct reports the leak in `list`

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

### Requirement: Containers that grow in place
A container of the standard library that starts empty in another value SHALL be memory of its own once checked code adds something to it, itself or in a callee. Freeing the value it is in SHALL free it only if that `deinit` does.

#### Scenario: Field that grows
- **WHEN** a checked function makes a struct whose field `items` is an empty `ArrayList`, appends to that field, and returns without a `deinit`
- **THEN** zct reports a leak of the field

#### Scenario: Callee that adds to a field
- **WHEN** a checked callee, and not the function itself, appends to that field
- **THEN** zct reports the same leak

#### Scenario: Field that grows in an arena
- **WHEN** what is appended is allocated by an arena's allocator
- **THEN** zct reports nothing

## MODIFIED Requirements

### Requirement: Borrows are shared or mutable
`&x`, `xs[a..b]`, `list.items` and a call that borrows its argument SHALL borrow from the owner. Several borrows of one owner, mutable ones included, MAY be alive at once.

#### Scenario: Two mutable borrows
- **WHEN** a checked function holds `const a = buf[0..4];` and `const b = buf[2..6];`, both `[]u8`, and writes `a[0]` while `b` is still used later
- **THEN** zct reports nothing

#### Scenario: Shared borrows together
- **WHEN** a checked function reads through two `[]const u8` slices of the same buffer
- **THEN** zct reports no borrow error

### Requirement: Borrows live until their last use
A borrow SHALL be alive from where it is taken until its last use, as in Rust's non-lexical lifetimes. Ending what it points at while it is alive SHALL be reported at that operation.

#### Scenario: Pointer into a list that grows
- **WHEN** a checked function takes `const p = &list.items[0];`, appends to `list`, then writes `p.* = 5`
- **THEN** zct reports an error at the append, with a note at the later use of `p`

#### Scenario: Borrow no longer used
- **WHEN** a checked function takes `const first = list.items[0];` by value, then appends to `list`
- **THEN** zct reports no error

### Requirement: Severity of borrow conflicts
A borrow conflict is a change to an owner, growing it included, that ends a borrow of it which is still used later. It SHALL be an error, or a warning with `--borrows warning`. Freeing, deinitializing or moving a borrowed owner SHALL stay an error in both cases, and so SHALL every other ownership error.

#### Scenario: Conflict as a warning
- **WHEN** `zct check --borrows warning` runs on a function that appends to `list` while a pointer into `list.items` is still used later
- **THEN** zct reports the conflict as a warning with the same text and notes, and exits with status 0

#### Scenario: Free stays an error
- **WHEN** `zct check --borrows warning` runs on a function that frees `buf` while a slice of it is still used later
- **THEN** zct reports an error at the free and exits with status 1
