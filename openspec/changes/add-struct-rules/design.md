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

### D2. The rule is a fact about each value that code gets

The plan was to make the rule part of the struct's type in the core, as the range of a `u8` is part of its type. As built, it is a fact that zct adds where a value enters a function: when a parameter comes in, when a call returns, when code reads a field or memory, and at the start of a loop. Contracts and loop invariants already work like that. The behaviour is the one the spec asks for, and the core stays as it was. The plan's version would have asked for a proof at every place that makes a struct in the core, which zct also does for its own copies while a value is being changed.

The other half is a claim, `struct rule`, where code makes or changes a value:

- a struct literal, and a constant or variable that a checked file declares
- an assignment to a field that the rule names, whether the value is a local, an element, in memory or in a variable of a file. A value inside another one is claimed first, then the one around it
- the return of a call that got the address of a field that the rule names. zct knows of that field only what the callee's `ensures` says, and proves the rule from that, also when the callee returned an error. This holds for a trusted callee with an `ensures` too: what it says may contradict the rule, and zct would then prove anything after the call. A call that gets both such an address and a pointer to the whole value is an error, since the callee would rely on a rule that the address lets it break. So is an address that code keeps, as in `const n = &s.len;`

An `undefined` local is claimed where code first uses it for more than assigning its fields. Until then zct relies on nothing about it. If code never assigned a field of it, there is no claim either: zct does not look for reads of undefined memory, here or anywhere else.

### D3. While a value is open, zct relies on no rule

After an assignment to a field, the value is open if the next statement assigns another field of the same value; the items of a destructuring count like statements. The rule is claimed at the last assignment of such a run. The alternatives were to prove it after each assignment, which rejects `self.buf = new; self.len = 0;`, and only at the end of the function, which would let a method it calls see a broken value.

While a value is open, another pointer may lead to it. The plan was to close it before each read of another value of its type. As built, zct relies on no rule at all while any value is open, so it does not have to know which pointers may be equal.

A run goes on only where nothing else can happen in between, which zct tells from the next statement alone:

- What it assigns runs no other code: no call, `&`, `if`, `switch`, `orelse`, `catch`, `try`, `and`, `or` or block.
- The path to the value goes through no pointer that is itself in memory. In `l.next.low = 9; l.next.next = other; l.next.high = 20;`, `l.next` may be `l`, and then the last line changes `other` and leaves `l` broken.

The second condition was wrong at first: it did not look at a value reached by such a pointer directly. The random test had not found it, since its random values never made the last line satisfy the rule of the other node. It does now, and so does a case. The extended test then found the second hole, the trusted callee above.

### D4. The caller's side comes first

What `&s` points at is `s`, so before the call zct states that the fields of one are those of the other, as it already does for field writes. After the call, `s` is a new value, and the callee's `ensures` about `self.*` is taken as a fact about it. This is useful without struct rules, and struct rules are of little use without it.

How it was built (task group 1):

- A contract that reads through a pointer is translated at the call, as code of the callee. So it is enough that zct knows what the new address points at: the value of the local, or of the field on the way to it. zct notes that before the call and again after it, when the local has its new value.
- The address of an element, as in `&xs[i]`, is not followed. After such a call zct notes an unknown value, since the memory of a local has no version of its own that the call could change. Before this change it kept the old value there. A precondition `n == 0` and an `ensures n == 1` then contradicted each other, and every error after that call was hidden. It took a first error at the call itself to get there, so no file passed that should not have.
- For a function that may return an error, the paths part at the call rather than at the `try`. The promise is then about the local as the call left it, also when the code tests the result later.
- The hand-written stack has `ensures self.len <= self.buf.len` on `pop() ?u8`, and its caller ignores the result. This only works if that line holds of a `null` too, so an `ensures` without a capture now does, and is claimed at `return null`. The `contracts` delta says so.
- An `ensures` and a loop's `invariant` now know that the length of a slice in a field is at least 0, as a precondition did. `s.len <= s.buf.len` failed right after `s.len = 0` without it.

### Rules on zct's own source

Two structs got a rule: `Parser` in `src/syntax.zig` (`p.pos <= p.src.len`) and `Line` in `src/annotations.zig` (`l.comment <= l.text and l.text <= l.end`). On a copy of the source with every file checked, 10 errors went away and 6 came, 1,219 to 1,215 in all:

| Struct | Gone | Added |
|---|---|---|
| `Parser` | 6 | 3 |
| `Line` | 4 | 3 |

Each of the 6 is where the code makes or changes a value. In `Parser` they are two resets, `p.pos = start` after a call, and `p.pos += token.len` after `std.mem.startsWith`, of which zct knows nothing. The gain is small because most errors on this source are about indexes that one value holds into a list of another, such as `index < t.locals.items.len`, which no rule of one struct can state.

## Risks / Trade-offs

- [The caller's side is harder than it looks] → Task 1.3 decides. If the stack written by hand does not pass after the first group, the rest is not built, and the plan comes back to Chris.
- [An open value is missed, and a broken rule passes] → Mutation tests for D3, a buggy twin for each case, which must also fail when Zig runs it, and random functions that must keep every rule when they run ([`evidence/`](evidence/README.md)).
- [Code that zct assumes keeps the rule breaks it] → The README lists it: unchecked and trusted code, and the standard library, such as `std.mem.swap(usize, &a.len, &b.len)`.
- [An assignment to a variable of a file is proven on its own] → `state.buf = new; state.len = 0;` is an error at the first line. Copy the value into a local, change that, and assign it back.
- [Slower, since each struct value carries more facts] → At most 5% more time on zct's own source without struct rules.
- [Unchecked code breaks the rule] → A note names each unchecked function that writes such a field, as for calls from unchecked code today.

## Provisional names

The change `add-struct-rules`, the capability `struct-rules`, `invariant` as the word before a struct, "open" for a changed value, "run" for assignments that count as one change, and the wording of the new errors and notes.
