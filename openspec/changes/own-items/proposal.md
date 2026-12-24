# Proposal

## Why

zct follows an allocation until code puts it into a list, a map or a slice, and then forgets who owns it. Leaks, double frees and uses after a free behind an item go unseen: 8 of 8 small programs with such a bug pass. Rust always knows who owns the items of a `Vec<String>`.

## What Changes

- A list, map or slice owns the memory that code stores in its items, until code frees the items, takes them out or hands them over.
- Ending or clearing a container whose items still own memory is a leak.
- A loop that frees each item ends their memory: a second one is a double free, and reading an item after it is a use after free.
- Taking an item out, as `pop` or `fetchRemove` do, hands its memory to the caller.
- Assigning a field that owns memory, as in `self.buf = try gpa.alloc(u8, n);`, is a leak if the old value is still there.
- zct gets contracts for the hash maps of the standard library.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `ownership`: memory behind items, and fields that lose their value.

## Impact

- `src/ownership.zig`, `src/flow.zig` and `src/std_table.zig`.
- More errors on real code, some of them false; the design sets a limit.
- Third of six changes. It comes after `quiet-ownership`, whose arenas and summaries it needs: many lists of slices live in an arena.
- The names Claude picked are provisional; the design lists them under Provisional names.
