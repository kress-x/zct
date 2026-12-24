# Proposal

## Why

With `report-around-gaps` built, zct names 23 of 50 past bugs of six public projects at the code their fix changes. Each of the other 27 was read. Six of them need only small changes to zct, and one of those breaks a rule zct already claims to check.

## What Changes

- A generic function that no checked code calls is checked once, with nothing known of its types. Today zct skips it.
- zct reads built-ins that do nothing at run time or only give a value, such as `@src()`, `@branchHint` and `@hasDecl`, and knows `@bitSizeOf` and `@sizeOf` of integers.
- `continue :label value` in a labeled `switch` goes round like a loop.
- An array may have a constant of the standard library as its length, such as `[std.Io.Dir.max_path_bytes]u8`.
- A field of a standard library type that zct's table leaves out no longer stops zct. Storing `arena.state` hands the arena over.
- A struct or union literal keeps what its fields borrow when code stores it or passes it to a call. The ownership spec asks for this already.
- The README says to give zct all files of a project, which finds one more of the 50.
- No syntax, command or option changes. The six projects get about 10% more errors.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `zig-subset`: generic functions without a checked caller, built-ins, labeled switches, array lengths and fields of standard library types.
- `ownership`: borrows in literals, and arenas handed over through their state.

Both come from `add-zct-v1`, which is built but not archived, so this change is archived after it and after `report-around-gaps`.

## Impact

- `src/translate.zig`, `src/flow.zig`, `src/ownership.zig` and `src/std_table.zig`.
- 1.01 to 1.34 times the instructions on the six projects in the prototype, which has four of the six parts.
- `evidence/README.md` names an unreported leak in zls, so it stays in this private repository.
- The names Claude picked are provisional; the design lists them under Provisional names.
