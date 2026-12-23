# Proposal

## Why

Checking zct's own source with every function checked needs 6.6 GB of memory. Chris asked whether tricks from HVM and Kind could make zct faster. Counting the work on 2026-12-23 showed that some do: zct keeps temporary memory long after its use, and works out the same types again and again.

## What Changes

- Memory is given back or used again as soon as the work that needed it ends, as HVM does with each node.
- A term that was evaluated before in the same place gives its value again, as sharing does in HVM.
- Values and small numbers take less room, and a call makes one value instead of one for each argument.
- The arithmetic procedure skips facts that say nothing about numbers, and has a short path for small numbers.
- Messages, verdicts and the laws digest stay the same, byte for byte.

A prototype of all of this needs 1.0 GB instead of 6.6, and about a quarter less processor time. Lazy arguments and remembering equal pairs, also tried, gained nothing and are left out; design.md has the numbers.

## Capabilities

### New Capabilities

- `check-memory`: how much memory a large run may need, and the processor work it may take next to zct before this change.

### Modified Capabilities

None. `add-zct-v1` is not archived yet, so the project has no main specs, and this change alters none of that change's requirements.

Names Claude picked are provisional; design.md lists them under Provisional names.

## Impact

- `src/core.zig`, `src/normalize.zig`, `src/check.zig` and `src/arith.zig` change most. `src/translate.zig`, `src/explain.zig` and `tests/core/arith.zig` change a little.
- No new dependency, option or message.
- `add-escalation-engine` gains from this: its task 1.1 asks what holds the 6.6 GB, and several threads need several times the memory of one. This change goes first.
