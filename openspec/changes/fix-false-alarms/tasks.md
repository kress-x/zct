# Tasks

## 1. Products

- [x] 1.1 Multiply products out with their factors in one order (design D1); verify with solver tests that `y * x` is `x * y`, that `(x + 1) * y` is `x * y + y`, and that a product of more than 16 parts still compares as before
- [x] 1.2 Multiply pairs of facts when a claim about a product fails (design D2); verify with cases for each scenario of the spec, a buggy twin for each, and the new expectation in `tests/cases/wide_integers.zig`
- [x] 1.3 Compare the solver with brute force over small numbers for at least 100,000 random sets of facts with products; verify that no claim it proves is false, and that the test fails when a sign in D2 is flipped on purpose
- [x] 1.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Impossible paths

- [x] 2.1 Look for a contradiction after a failed goal (design D3); verify with cases for each scenario of the spec, among them an error after an unproven index
- [x] 2.2 List each path that zct calls impossible on its own source and in Zig's library, and read a sample of 30; verify that each is, and write the result into design.md
- [x] 2.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Field writes

- [x] 3.1 Keep the lengths of the slices beside a written field (design D4); verify with cases for each scenario of the spec
- [x] 3.2 Make it cheap (design D4); verify by five runs before and after that zct's own source takes at most 5% more, `std/crypto/aes/soft.zig` at most 10% and `std/zig/parser_generated_oracle.zig` at most 1.5 times as long, all three fixes included. If that fails, leave this fix out and say so in the spec and to Chris
- [x] 3.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 4. Integration

- [x] 4.1 Compare the errors on zct's own source and on each file of Zig's library before and after; verify that none is added, and read each kind of error that is gone, products aside
- [x] 4.2 Measure time on zct's own source, five runs each; verify that it is at most 5% more than before, and that no file of Zig's library takes 1.5 times as long, except `std/crypto/argon2.zig`, which Chris accepted with the reason in design.md
- [x] 4.3 Say in the README which claims about products zct proves; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
