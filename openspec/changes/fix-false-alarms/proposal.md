# Proposal

## Why

zct rejects everyday Zig that is right. `@as(u16, a) * b` for two `u8` and the pixel lookup `px[y * w + x]` fail, code on a path that no run reaches gets errors, and after `self.len += 1` zct no longer knows `self.buf.len`. A first run on a real project would drown in such errors. Chris asked for the first two to be fixed on 2026-12-23; the third turned up while this plan was tested.

## What Changes

- zct proves claims about products of variables with known limits, such as `w * h` and `y * w + x < w * h`.
- zct reports nothing on a path whose facts contradict each other, whatever the claim is about.
- After a write to one field through a pointer, zct still knows the lengths of the slices in the other fields.
- No syntax, command or option changes. Real bugs stay errors: the tests hold a buggy twin for each case that now passes.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `arithmetic`: products of variables are no longer opaque, and facts that contradict each other end a path.
- `zig-subset`: which facts survive a write to a field.

Both come from `add-zct-v1`, which is built but not archived, so this change is archived after it.

## Impact

- `src/arith.zig`, `src/check.zig`, `src/core.zig` and `src/translate.zig`; one expectation in `tests/cases/wide_integers.zig` that records the product limit as known.
- More time: in the prototype about 6% on zct's own source and 16% on a file of Zig's library, most of it from the third fix. The design sets limits, and the third fix must get cheaper to meet them.
- The names Claude picked are provisional; the design lists them under Provisional names.
