# Prototype of the three fixes, 2026-12-23

`prototype.patch` applies to `27ef589`. It is a prototype: it has no tests of its own, and its names are provisional. Measured on klap1-mac.

## Cases

| File | Errors before | After |
|---|---|---|
| `true.zig.txt`: 13 functions that are right | 30 | 0 |
| `false.zig.txt`: 14 functions, each with a planted bug | at least one in each | at least one in each |
| `stack.zig.txt`: a stack that states its rule by hand | 8 | 6, all at calls that pass an address (see `add-struct-rules`) |

In `false.zig.txt` the overflow after `assert(a > 3)` under `if (a < 2)` is no longer reported, since only the `assert` can fail there. The `assert` is.

`zig build test`: 258 of 258 unit tests pass, and 74 of 75 cases. The other, `wide_integers.zig`, expects an error at a product of two `u64` in a `u128`, and says itself that it is a limit of zct.

## Real code

| Code | Errors before | After | Added |
|---|---|---|---|
| Zig 0.17.1's `std`, 563 files, each error counted once | 9,467 | 9,358 | 0 |

Of the 109 that are gone, 72 are about a product. Of the other 37, these four looked wrong at first and were read in the code. All four are right. The rest was only skimmed, and task 4.1 reads it:

- `crypto/bcrypt.zig:612`, `i < 32`: true, from `i * stride < key.len` and `stride = (key.len + 31) / 32`.
- `compress/flate/Compress.zig:1086`, `heap[min] < nodes.len`: on the path where it was reported, `r < heap.len` and `l >= heap.len` with `r = l + 1`, which is impossible.
- `zig/Ast/Render.zig:3545`, a division by zero: `new > old` gives `new / old >= 1`, and `old == 0` is a claim of its own.
- `crypto/argon2.zig:425`, `memory - 1 >= 0`: follows from the claim on the line before, which is still reported.

On zct's own source 3 errors are gone with the first two fixes, among them two for `i64 * i64` in an `i128`.

## Time

User time in seconds, one thread, five runs each, alternating. The library files were run at a load of 6.

| Code | Before | Products and paths | All three |
|---|---|---|---|
| zct's own source | 2.74 to 2.85 | 2.78 to 2.86 | 2.90 to 2.91 |
| `std/crypto/aes/soft.zig` | 4.99 to 5.13 | 5.28 to 5.34 | 5.80 to 5.87 |
| `std/zig/parser_generated_oracle.zig` | 0.61 to 0.63 | 0.64 to 0.65 | 1.12 to 1.14 |

The two columns for zct's own source with fixes come from two sessions, each with its own runs of the version before: 2.75 to 2.85, and 2.74 to 2.78.

## Mistakes on the way

- The first check for impossible paths ran inside the solver over all facts: 15% slower on zct's own source, and it broke a test that says unrelated facts play no role.
- A first comparison over the library ran six processes into one pipe, which mixed their lines and showed 1,823 errors gone. With a file for each, it is 109.

# The finished change, 2026-12-23

`27ef589` against `74ccf32`, on klap1-mac.

| Code | Errors before | After | Added |
|---|---|---|---|
| zct's own source | 1,222 | 1,219 | 0 |
| Zig 0.17.1's `std`, 563 files | 9,466 | 9,363 | 0 |
| TigerBeetle `aea893f`, 131 files with every function checked | 2,856 | 2,824 | 0 |

- All 36 errors gone from `std` that are not about a product were read, and the one from zct's own source: each was a false alarm.
- The impossible path check accounts for one of them (design D3).
- Brute force: about 2 million random sets of facts over all versions, no false proof and no wrong counterexample in the last one. It found an old bug: values shown for a claim about a product could break a fact about its factors.
- `zig build test` passes on klap0-devuan at `74ccf32`: 376 of 376 tests.

## TigerBeetle

TigerBeetle is written for Zig 0.16. 265 of its 282 files parse with 0.17.1. Every function in 131 of them was checked, with `--module stdx=src/stdx/stdx.zig` and no annotation of its own.

| Kind of error | Left |
|---|---|
| `assert` | 606 |
| precondition of a callee | 423 |
| overflow | 397 |
| index out of bounds | 227 |
| null unwrap | 172 |
| `unreachable` | 117 |
| cast | 53 |
| division by zero | 21 |

The errors that are gone are mostly optionals and enums that zct now remembers across a write to another field. 295 of the errors left name `self.`: they need rules about a struct's fields, which `add-struct-rules` adds.

None of the 2,824 was judged to be a real bug or a false alarm: they are what zct says of code that nobody wrote rules for.
