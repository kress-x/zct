# Proposal

## Why

Most Zig containers rest on a rule that is written nowhere, such as "`len` is never more than `buf.len`". Today each method must repeat it as an `assert` and an `ensures`, and even then zct forgets it when a caller passes `&stack`. A type that carries its own rule is what dependent types are best at, and Chris asked for it on 2026-12-23.

## What Changes

- `//@ invariant |s| s.len <= s.buf.len` before `const Stack = struct {` states a rule that every `Stack` keeps. `invariant` is the word zct already has for loops.
- zct relies on the rule wherever checked code gets a `Stack`, and proves it wherever checked code makes or changes one.
- A method may break the rule for a moment while it updates several fields in a row.
- A call that takes `&stack` keeps what zct knew about `stack`, and the callee's `ensures` about `self` reaches the caller. This helps code without struct rules too.

## Capabilities

### New Capabilities

- `struct-rules`: how a struct states a rule, where zct relies on it and where it proves it.

### Modified Capabilities

- `annotations`: where `invariant` may stand.
- `zig-subset`: what a caller knows about a local before and after passing its address.
- `laws-digest`: struct rules are covered.

The last three come from `add-zct-v1`, which is built but not archived, so this change is archived after it.

## Impact

- `src/annotations.zig`, `src/translate.zig`, `src/digest.zig`, and the README.
- Code without struct rules may lose errors, as zct knows more after calls, but gets no new ones.
- The names Claude picked are provisional; the design lists them under Provisional names.
