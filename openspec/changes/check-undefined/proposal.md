# Proposal

## Why

zct takes `undefined` for any value of its type, so it says nothing when code reads memory that nobody wrote. Rust refuses such code. A throwaway prototype found two unknown bugs in the six test projects, one of which crashes zigimg with a JPEG that has one byte changed.

## What Changes

- Reading a local, a field or an element that may still be undefined is an error.
- The same holds for memory from `alloc` and `create` that the function has not written yet.
- `x = undefined` makes `x` undefined again.
- Memory whose address goes to a call counts as written by it, so passing a buffer to a reader stays quiet.
- No syntax, command or option changes.

## Capabilities

### New Capabilities

- `undefined-memory`: when memory counts as undefined, and which reads of it are errors.

### Modified Capabilities

None.

## Impact

- `src/translate.zig`, which already follows the value of each local on each path.
- In the prototype, 29 reports on 11,327 functions, 15 of them real.
- `evidence/` names unreported bugs of zigimg and ghostty, so it stays in this private repository.
- First of six changes that close the gaps between zct and Rust. It depends on none of the others.
- The names Claude picked are provisional; the design lists them under Provisional names.
