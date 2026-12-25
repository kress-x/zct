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

### Requirement: One doubt for each place
Doubts SHALL be counted once for each place in the code, with a note there for every other value that they are about.

#### Scenario: Two values in doubt at one place
- **WHEN** a call that zct cannot read may end what `a` and what `b` point at, and both are still used after it
- **THEN** zct counts one doubt at the call

### Requirement: Owners named by a condition
A function that uses up a parameter on some paths only SHALL be a doubt, since its caller may know which path it takes. So SHALL a value of its own that a function frees only under a flag, that is a local whose value is known on each path or a field, unless the branch without the free does something else instead. A variant of a union that holds no pointer SHALL own nothing in its prong. The condition SHALL excuse a leak only, and no use of what may be freed.

#### Scenario: Tag that says who owns it
- **WHEN** a checked function frees `buffer.data` only in the prong `.heap` of `switch (buffer.kind)`
- **THEN** zct counts a doubt at the function and reports no error

#### Scenario: Other condition
- **WHEN** a checked function frees its parameter `buf` only if another parameter `done` is true
- **THEN** zct counts a doubt at the function and reports no error

#### Scenario: Flag that says who frees
- **WHEN** a checked function allocates `buf`, sets the local `keep` on some paths, and ends with `if (!keep) gpa.free(buf);`
- **THEN** zct counts a doubt at the return and reports no leak

#### Scenario: Condition that says nothing about it
- **WHEN** a checked function allocates `buf` and frees it only if its parameter `c` is true
- **THEN** zct reports the leak

#### Scenario: Use after a free under a flag
- **WHEN** a checked function runs `if (done) gpa.free(buf);` and then reads `buf[0]`
- **THEN** zct reports the use after free

#### Scenario: Variant without a value
- **WHEN** a checked function frees the payload of the prong `.heap` and does nothing in the prong `.none`, which has no payload
- **THEN** zct reports nothing

#### Scenario: Loop without a condition
- **WHEN** a checked function takes `buf` from the `break` of a `while (true)` and frees it after the loop
- **THEN** zct reports nothing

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

#### Scenario: Call that may be of another function
- **WHEN** the only call that may reach a function with a parameter `arena` is `file.openWith(gpa)`, where zct does not know the type of `file`
- **THEN** the name of the parameter counts, and zct reports no leak

#### Scenario: Some callers with an arena
- **WHEN** one checked caller passes `list` an arena's allocator, and another passes one that zct cannot tell
- **THEN** zct counts a doubt at the leak in `list`, with a note at the second call

### Requirement: Arenas behind fields
An `Allocator` field of a type that the checked code declares SHALL count as an arena if each literal and each assignment that zct sees gives it the allocator of an arena. If only some do and zct cannot tell what the others give it, a leak of what it allocates SHALL be a doubt. If one gives it a general-purpose allocator, the leak SHALL be an error, with a note at that place.

#### Scenario: Allocator in a field
- **WHEN** a method allocates with `self.alloc` and never frees, and each value of its type gets `arena.allocator()` in `alloc`
- **THEN** zct reports no leak

#### Scenario: Field that one value fills otherwise
- **WHEN** another checked function makes a value of that type with a general-purpose allocator
- **THEN** zct reports the leak, with a note at that literal

#### Scenario: Field that zct cannot tell
- **WHEN** another checked function makes a value of that type with an allocator whose origin zct cannot tell
- **THEN** zct counts a doubt at the leak, with a note at that literal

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

### Requirement: Functions zct reads in part
Where a checked function has a construct that zct cannot read, zct SHALL say nothing about its ownership, and SHALL use what it could read for the callers. An argument that reaches a part it cannot read SHALL count as one that may be freed or kept there. One that reaches only the parts it can read SHALL stay the caller's.

#### Scenario: Argument that unread code gets
- **WHEN** checked code allocates `data` and passes it to a function that hands it on after a construct zct cannot read
- **THEN** zct reports no leak of `data`

#### Scenario: Argument that only read code gets
- **WHEN** such a function only reads the length of the argument before that construct
- **THEN** zct reports the leak in the caller

#### Scenario: Result of a function read in part
- **WHEN** such a function returns a value with a `deinit` that it allocated, and the caller drops it
- **THEN** zct reports the leak in the caller

### Requirement: Values taken out of a field
A function that returns what a field of its parameter holds, and gives the field another value, SHALL hand the caller that value only if the type's `deinit` frees the field or the caller put its own memory there.

#### Scenario: Iterator
- **WHEN** a checked method `next` returns `it.current` and sets it to the next node, and the type has no `deinit`
- **THEN** zct reports no leak of the node

#### Scenario: Field that its `deinit` frees
- **WHEN** a checked method returns `s.data` and sets it to `null`, the type's `deinit` frees `data`, and the caller drops the result
- **THEN** zct reports the leak in the caller

#### Scenario: What the caller put there
- **WHEN** checked code allocates `h.data`, gets it back from a method that swaps it for another slice, and drops it
- **THEN** zct reports the leak

#### Scenario: Address of a constant
- **WHEN** a checked function returns `list orelse &nothing`, where `nothing` is a constant of the file
- **THEN** zct reports nothing

#### Scenario: Slice that a list takes over
- **WHEN** checked code makes a list with `.fromOwnedSlice(text)` and deinitializes the list
- **THEN** zct reports no leak of `text`

#### Scenario: Slice of a list in an arena
- **WHEN** checked code takes `out.toOwnedSlice()` of a writer that allocates in an arena
- **THEN** zct reports no leak of the slice

### Requirement: What a `deinit` leaves
A `deinit` that zct can read SHALL end only what its code frees or overwrites. The other fields SHALL stay as they were. The `deinit` of a container of the standard library SHALL end the whole container.

#### Scenario: Allocator read after the `deinit`
- **WHEN** checked code runs `k.deinit(); k.gpa.destroy(k);` and that `deinit` only frees `k.data`
- **THEN** zct reports nothing

#### Scenario: Value that the `deinit` overwrites
- **WHEN** the `deinit` ends with `k.* = undefined`
- **THEN** zct reports the read of `k.gpa` as a use after free

#### Scenario: Memory that the `deinit` frees
- **WHEN** checked code holds `const data = k.data;`, calls the `deinit` that frees it, and then reads `data[0]`
- **THEN** zct reports the conflict at the `deinit`

#### Scenario: Memory that the `deinit` leaves
- **WHEN** checked code holds `const label = k.label;`, calls a `deinit` that leaves `label` alone, and then reads `label[0]`
- **THEN** zct reports nothing

#### Scenario: Arena that another value goes on with
- **WHEN** a checked `init` returns a value with `arena.state` of a local arena, and the caller drops that value
- **THEN** zct reports nothing in the `init`, and the leak in the caller

#### Scenario: Part that the `deinit` leaves
- **WHEN** checked code calls `reader.deinit()`, which frees `extra` only, and then frees `reader.static`
- **THEN** zct reports nothing, and a double free if it frees `reader.extra` instead

#### Scenario: Value that a capture points at
- **WHEN** checked code calls `reader.deinit()` twice in `if (conn.reader) |*reader|`
- **THEN** zct reports a double free of `conn.reader`

#### Scenario: `deinit` that frees its own memory
- **WHEN** checked code calls `made.deinit()`, which ends with `gpa.destroy(node)` for its receiver, and then `gpa.destroy(made)`
- **THEN** zct reports a double free

#### Scenario: `deinit` that a flag turns off
- **WHEN** a checked function has `defer b.deinit();` and returns `b.finish()`, which sets the flag that makes the `deinit` do nothing
- **THEN** zct counts a doubt at the `deinit` and reports no error

#### Scenario: Result that may own nothing
- **WHEN** a checked function drops the result of a callee that hands on one of which zct cannot tell whether it owns anything
- **THEN** zct counts a doubt and reports no leak

### Requirement: Values kept and shared
A value that several parts of one result hold SHALL be one value, which that result's `deinit` frees. A function that frees an argument on some paths and stores it on the others SHALL use it up. What a function that a thread or task starts with gets SHALL be what that function uses up.

#### Scenario: Two fields that hold one value
- **WHEN** a checked `init` puts one allocation in the fields `active` and `all`, and the `deinit` frees what is in `all`
- **THEN** zct reports nothing where the value is deinitialized, and one leak where it is dropped

#### Scenario: Container with an allocator of its own
- **WHEN** checked code passes a scanner made with `gpa`, and an arena's allocator, to one call
- **THEN** zct does not take the scanner's memory for the arena's

#### Scenario: Freed or kept
- **WHEN** a checked method frees its argument if the pool is full, and stores it in the pool otherwise
- **THEN** zct reports nothing in the method, and no leak in its callers

#### Scenario: Function that a thread starts with
- **WHEN** checked code allocates `text` and runs `io.async(finish, .{ gpa, text })`, where `finish` frees it
- **THEN** zct reports no leak

#### Scenario: Buffer with an allocator behind it
- **WHEN** checked code allocates from a `BufferFirstAllocator` over an arena's allocator
- **THEN** zct reports no leak, and one if the allocator behind the buffer is a general-purpose one

### Requirement: Copied values
A copy of a value that owns memory SHALL be another name of it until one of the two changes. Freeing it through one name SHALL end it for both. A literal of a type with a `deinit` SHALL own only what its parts own.

#### Scenario: Copy that is freed through either name
- **WHEN** checked code runs `var other = list;` and deinitializes only `other`
- **THEN** zct reports nothing

#### Scenario: Copy that is freed through both names
- **WHEN** checked code deinitializes `other` and then `list`
- **THEN** zct reports a double free

#### Scenario: Copy that changes
- **WHEN** checked code appends to `other` and then reads `list.items`
- **THEN** zct reports a use after move

#### Scenario: Copy that nothing frees
- **WHEN** checked code deinitializes neither name
- **THEN** zct reports one leak

#### Scenario: Method that gives back its receiver
- **WHEN** checked code runs `_ = log.level(1);`, where `level` takes its receiver by value and ends with `return l;`, and goes on with `log`
- **THEN** zct reports nothing, and a double free if code deinitializes both the result and `log`

#### Scenario: Method that only calls the `deinit`
- **WHEN** checked code ends a value with a method `close` that calls its `deinit`
- **THEN** zct reports nothing, and a double free if the `deinit` follows

#### Scenario: Literal whose parts are freed one by one
- **WHEN** checked code makes `.{ .name = try gpa.dupe(u8, "x") }` of a type with a `deinit`, and frees `pair.name`
- **THEN** zct reports nothing

#### Scenario: Literal that owns nothing
- **WHEN** checked code makes such a literal from constants and drops it
- **THEN** zct reports nothing

#### Scenario: Literal with a part that nothing frees
- **WHEN** checked code makes such a literal with an allocated `name` and drops it
- **THEN** zct reports the leak

#### Scenario: Slice that goes forward
- **WHEN** checked code runs `rest = rest[1..]` for a copy `rest` of the slice `text`
- **THEN** zct reports nothing

### Requirement: Keys a map may already hold
Where a map tells whether it had the key, a new key SHALL be the map's only on the paths where it had none. What a call takes out of a container SHALL no longer be the container's.

#### Scenario: Key that the map had
- **WHEN** checked code gives `getOrPut` an allocated key and frees that key if `found_existing` is true
- **THEN** zct reports nothing

#### Scenario: Key that the map had and nothing frees
- **WHEN** checked code returns without a free if `found_existing` is true
- **THEN** zct reports the leak at that return

#### Scenario: Item that a container gives up
- **WHEN** checked code puts an allocated key in a map, removes it again and frees it
- **THEN** zct reports nothing

### Requirement: Values handed on to a result
What a callee puts into its result, or into memory that the result leads to, SHALL be the caller's from then on, and not before the call succeeds. zct SHALL count a doubt where it knows only that something may lead there.

#### Scenario: Part of a result that its `deinit` frees
- **WHEN** a checked function returns `Outer.init(own)`, and the `deinit` of `Outer` ends `own`
- **THEN** zct reports nothing there, and a leak in a caller that drops the result

#### Scenario: Call that fails first
- **WHEN** a checked function passes `own` to a callee that may fail before it stores it, without an `errdefer`
- **THEN** zct reports the leak if the call fails

#### Scenario: Memory that a callee made
- **WHEN** a checked callee stores `term` in memory that it allocates and returns
- **THEN** zct reports no leak of `term` where that memory is returned or freed with `term`, and one where only that memory is freed

#### Scenario: Memory of the caller that points at it
- **WHEN** checked code allocates `text`, and a callee stores something that borrows from it in a parameter
- **THEN** zct counts a doubt at the leak of `text`

#### Scenario: Result that a part speaks for
- **WHEN** checked code returns a result only if its field `n`, which is no pointer, is not zero
- **THEN** zct counts a doubt on the other paths and reports no leak

#### Scenario: Arms that are all errors
- **WHEN** a checked function returns a `switch` whose arms are all errors, below an `errdefer` that frees `buf`
- **THEN** zct reports no leak

#### Scenario: State of an arena
- **WHEN** checked code passes `arena.state` to a function that promotes and deinitializes it
- **THEN** zct reports no leak, and a use after free if code deinitializes the arena too

#### Scenario: Promoted arena that grows
- **WHEN** checked code runs `var arena = keeper.arena.promote(gpa);`, allocates from it, and may fail before `keeper.arena = arena.state;`
- **THEN** zct reports that the arena is not deinitialized if this fails

#### Scenario: Prong that forgets its value
- **WHEN** a checked function looks at a union in one `switch`, and frees its payload in the next
- **THEN** zct reports nothing

### Requirement: Items of a container
A change to a part of one item SHALL end only what points into that part. Where zct cannot tell which item or part a pointer leads to, the conflict SHALL be a doubt.

#### Scenario: Items freed one by one
- **WHEN** checked code frees a list in each value of a map while it still reads the keys
- **THEN** zct reports nothing at the free

#### Scenario: Another part of the item
- **WHEN** checked code holds `&item.n` while it deinitializes `item.text`
- **THEN** zct reports nothing, and a conflict if it holds `&item.text` instead

#### Scenario: Item that an iterator gives
- **WHEN** checked code changes `entry.value_ptr.*` while it still uses `entry.key_ptr.*`
- **THEN** zct counts a doubt

#### Scenario: Container without memory of its own
- **WHEN** checked code removes an item of an `EnumMap` while it iterates over it
- **THEN** zct reports nothing

#### Scenario: Call that gets only what leads there
- **WHEN** checked code frees `buf` while `conn.reader` points into it, and then passes `conn` to a function that may not look at `reader`
- **THEN** zct counts a doubt at the free

#### Scenario: Result that says whether it was kept
- **WHEN** checked code frees `refs` only if `queue.push(refs)` returned 0, which is the case where the queue did not keep it
- **THEN** zct counts a doubt at the free and reports no error

### Requirement: Values of the library
zct SHALL use what the standard library documents about its types: an allocator's state is no memory that it allocated, a container without room owns nothing, a `toOwned` method empties its receiver, a sort moves items within their memory, and what an item points at does not move with it.

#### Scenario: Allocator with a state
- **WHEN** checked code deinitializes a value made with `debug.allocator()` before it deinitializes `debug`
- **THEN** zct reports nothing

#### Scenario: First call that fails
- **WHEN** checked code runs `try text.ensureTotalCapacity(n);` on a new writer before its `defer text.deinit();`
- **THEN** zct reports no leak, and one if a second such call comes before the `defer`

#### Scenario: Value that a `toOwned` empties
- **WHEN** checked code has `errdefer bundle.deinit();` and returns `try bundle.toOwnedBundle("")`
- **THEN** zct reports nothing

#### Scenario: Items that a sort moves
- **WHEN** checked code holds `names.keys()` while it sorts `names`
- **THEN** zct reports nothing, and a conflict if it puts a key instead

#### Scenario: What an item points at
- **WHEN** checked code holds the slice that `names.get(id)` returned while the map grows
- **THEN** zct reports nothing, and a conflict if it holds the result of `getPtr` instead

### Requirement: Values that code reads
A call or an expression that only reads a value SHALL not count as a use of memory that it does not look at, nor as one that keeps or takes the value.

#### Scenario: Length of a freed slice
- **WHEN** checked code reads `buf.len` of a local slice after `gpa.free(buf)`
- **THEN** zct reports nothing, and a use after free if it reads `buf[0]`

#### Scenario: Method that takes a value
- **WHEN** checked code keeps the text that a method with a by-value receiver returned, while the map that held the receiver grows
- **THEN** zct reports nothing

#### Scenario: Text that a map got before
- **WHEN** checked code gives `getOrPut` the text `own` and then writes `entry.key_ptr.* = own`
- **THEN** zct reports no cycle

#### Scenario: Constant of a local type
- **WHEN** a checked function runs `const T = Table(n);` and returns `&T.data`, a constant of that type
- **THEN** zct reports nothing

#### Scenario: Node of a list
- **WHEN** checked code allocates `n` and passes `&n.node` to a list
- **THEN** zct reports no leak of `n`

#### Scenario: Arm that cannot fail
- **WHEN** a checked function that may fail returns an `if` whose arms are all plain values
- **THEN** zct reports nothing about a failure of that return

#### Scenario: Result made of an argument
- **WHEN** a checked callee returns its by-value receiver inside another value, and the caller drops the result
- **THEN** zct reports one leak, and none if the caller deinitializes the result

#### Scenario: Result of arms that zct cannot read
- **WHEN** a checked callee returns its receiver inside the arms of a `switch` over a type parameter
- **THEN** zct takes the receiver to be in the result

#### Scenario: Value over an arena
- **WHEN** a value made with an arena's allocator is deinitialized before the arena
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

### Requirement: Returned borrows name their source
A returned pointer or slice that is not a resource SHALL borrow from each parameter it may come from. When several qualify, `//@ ensures |r| borrows(r, p)` MAY say which, and zct SHALL prove it. Without such a line, zct SHALL count a doubt. `borrows` SHALL be a built-in spec function.

#### Scenario: Ambiguous source
- **WHEN** a checked function takes two slices `a` and `b` and returns a slice of one of them with no `borrows` line
- **THEN** zct counts a doubt that names `//@ ensures |r| borrows(r, a)` and the same for `b`, and the result borrows from both in each caller

#### Scenario: Caller keeps the source alive
- **WHEN** a checked caller gets `r` from `longest(a, b)` with `//@ ensures |r| borrows(r, a)`, then frees `a` while `r` is still used
- **THEN** zct reports an error at the free
