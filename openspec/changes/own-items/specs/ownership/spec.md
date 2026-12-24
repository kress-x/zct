# Spec Delta

## ADDED Requirements

### Requirement: Items that own memory
Storing a resource in an item of a list, map or slice SHALL hand it to the container's items. The items SHALL own memory until code frees them all, takes them out or hands the container over. A value stored that is no resource, such as a borrow, SHALL give the items nothing to free.

#### Scenario: List deinitialized, not its items
- **WHEN** a checked function appends `try gpa.alloc(u8, 4)` to `list` and only runs `list.deinit(gpa)`
- **THEN** zct reports that the items of `list` leak, with a note at the allocation

#### Scenario: Map deinitialized, not its values
- **WHEN** a checked function puts a new allocation into a `std.StringHashMapUnmanaged([]u8)` and only deinitializes the map
- **THEN** zct reports that the values of the map leak

#### Scenario: Slice of slices
- **WHEN** a checked function stores a new allocation in `a[0]` and then frees only `a`
- **THEN** zct reports that the items of `a` leak

#### Scenario: Items from an arena
- **WHEN** the items were allocated from an arena
- **THEN** zct reports nothing about them

#### Scenario: Borrowed items
- **WHEN** a checked function appends slices of its parameter `text` to `list`, and deinitializes `list`
- **THEN** zct reports no leak

### Requirement: Loops that end the items
A loop over all items that frees, destroys or deinitializes each one on every path through its body SHALL end the memory of the items. After it, using what an item points at SHALL be a use after free, and ending the items again a double free. A loop that may skip an item or stop early SHALL leave them owned.

#### Scenario: Items freed before the list
- **WHEN** a checked function runs `for (list.items) |x| gpa.free(x);` and then `list.deinit(gpa)`
- **THEN** zct reports nothing

#### Scenario: Freed twice
- **WHEN** two such loops run one after the other
- **THEN** zct reports a double free in the second, with a note at the first

#### Scenario: Read after the loop
- **WHEN** a checked function reads `list.items[0][0]` after such a loop
- **THEN** zct reports a use after free

#### Scenario: Loop that skips items
- **WHEN** the loop runs `continue` for some items without freeing them, and `list.deinit(gpa)` follows
- **THEN** zct reports that the items may leak

### Requirement: Items taken out
A call that takes an item out of a container whose items own memory, such as `pop`, `orderedRemove`, `swapRemove` or `fetchRemove`, SHALL give the item's memory to the caller. A call that drops items, such as `clearRetainingCapacity` or `remove`, SHALL be a leak while they own memory. `toOwnedSlice` SHALL hand the items over with the slice.

#### Scenario: Popped and dropped
- **WHEN** a checked function runs `_ = list.pop();` on a list whose items own memory
- **THEN** zct reports a leak at the call

#### Scenario: Cleared
- **WHEN** a checked function clears such a list with `clearRetainingCapacity` without ending its items
- **THEN** zct reports a leak at the call

### Requirement: Containers in fields
The items of a container field SHALL own memory if the `deinit` of the type that holds it ends them, and borrow otherwise. Storing a resource in the items of a field that does not own them SHALL be a leak.

#### Scenario: Deinit that frees the items
- **WHEN** a type's `deinit` frees each item of `self.names` and then `self.names`, and a method appends a new allocation to it
- **THEN** zct reports nothing

#### Scenario: Deinit that forgets them
- **WHEN** that `deinit` only runs `self.names.deinit(gpa)`
- **THEN** zct reports a leak where the method stores the allocation, with a note at the `deinit`

### Requirement: Fields that lose their value
Assigning a field that its type's `deinit` frees SHALL be a leak if the field may still own memory. It SHALL own none after code freed it, moved it away, set it to an empty value or `undefined`, or while the value is still being made.

#### Scenario: Buffer replaced
- **WHEN** a method runs `self.buf = try gpa.alloc(u8, n);`, `deinit` frees `self.buf`, and nothing freed it before
- **THEN** zct reports that the assignment drops the old `self.buf`

#### Scenario: Freed first
- **WHEN** the method runs `gpa.free(self.buf);` before the assignment
- **THEN** zct reports nothing about the assignment

#### Scenario: First value
- **WHEN** a function sets `self.* = undefined;` or gets a new object from `create`, and then assigns `self.buf`
- **THEN** zct reports nothing
