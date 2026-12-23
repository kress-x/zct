# Design

## Context

See proposal.md for why. A struct's rule could be a shorthand for an `assert` and an `ensures` in each method. Writing that out by hand ([`evidence/stack_by_hand.zig.txt`](evidence/README.md)) showed that it does not work today: of the 8 errors for a correct stack, 2 come from field writes, which `fix-false-alarms` fixes, and 6 from calls that pass `&s`, where zct loses what it knew about `s`. The planted bug, `self.len += 2`, is found in both versions.

This design is less certain than those of `fix-false-alarms` and `help-write-rules`, since nothing past the field writes was built. The first task group is the test of that.

## Goals / Non-Goals

**Goals:**

- One line on the type replaces an assert and an `ensures` in each method.
- No value that breaks its rule passes unseen from checked code into other code.

**Non-Goals:**

- Rules on enums, unions and generic structs (`return struct {`). A generic struct has no name in the file until it is made, and most of the value can be tested without it. zct says so when it meets one.
- Rules about what a slice holds, such as "sorted". A `//@ spec` function may be used where zct can already state it.
- Values in slices, lists and maps: zct relies on their rule, but a write such as `stacks[i].len = 9` is held to it like any other.

## Decisions

### D1. The syntax is `invariant` with a capture

`//@ invariant |s| P` before the struct reads like `//@ ensures |r| P` before a function, and adds no word. Alternatives: a new word such as `where`; the rule inside the struct, where `self` has no meaning outside a method; and a method `fn invariant(self)`, which Zig would compile although nothing calls it.

### D2. The rule is part of the type

In the core, an integer of type `u8` is already a value with a proof of its range (`refined`), and every place that makes an unknown value takes the range from there. The rule becomes one more part of that proof for a struct. So parameters, results, fields, loop variables and memory all get it from one place, and forgetting a place can only cost a false alarm.

The other half, proving it, does not come for free: a struct literal and a field write need a claim of their own.

### D3. A changed value is open until something else can see it

After a field write, zct marks the value as open and does not use its rule. It closes the value, and proves the rule, before the next statement that is no assignment to a field of the same value. The alternatives were to prove it after each assignment, which rejects `self.buf = new; self.len = 0;`, and only at the end of the function, which would let a method it calls see a broken value.

While a value is open, another pointer may lead to the same value. zct therefore also closes it before it reads another value of the type from memory.

### D4. The caller's side comes first

What `&s` points at is `s`, so before the call zct states that the fields of one are those of the other, as it already does for field writes. After the call, `s` is a new value, and the callee's `ensures` about `self.*` is taken as a fact about it. This is useful without struct rules, and struct rules are of little use without it.

How it was built (task group 1):

- A contract that reads through a pointer is translated at the call, as code of the callee. So it is enough that zct knows what the new address points at: the value of the local, or of the field on the way to it. zct notes that before the call and again after it, when the local has its new value.
- The address of an element, as in `&xs[i]`, is not followed. After such a call zct notes an unknown value, since the memory of a local has no version of its own that the call could change. Before this change it kept the old value there. A precondition `n == 0` and an `ensures n == 1` then contradicted each other, and every error after that call was hidden. It took a first error at the call itself to get there, so no file passed that should not have.
- For a function that may return an error, the paths part at the call rather than at the `try`. The promise is then about the local as the call left it, also when the code tests the result later.
- The hand-written stack has `ensures self.len <= self.buf.len` on `pop() ?u8`, and its caller ignores the result. This only works if that line holds of a `null` too, so an `ensures` without a capture now does, and is claimed at `return null`. The `contracts` delta says so.
- An `ensures` and a loop's `invariant` now know that the length of a slice in a field is at least 0, as a precondition did. `s.len <= s.buf.len` failed right after `s.len = 0` without it.

## Risks / Trade-offs

- [The caller's side is harder than it looks] → Task 1.3 decides. If the stack written by hand does not pass after the first group, the rest is not built, and the plan comes back to Chris.
- [An open value is missed, and a broken rule passes] → Mutation tests for D3, and a buggy twin for each case, which must also fail when Zig runs it.
- [Slower, since each struct value carries more facts] → At most 5% more time on zct's own source without struct rules.
- [Unchecked code breaks the rule] → A note names each unchecked function that writes such a field, as for calls from unchecked code today.

## Provisional names

The change `add-struct-rules`, the capability `struct-rules`, `invariant` as the word before a struct, "open" and "close" for a changed value, and the wording of the new errors and notes.
