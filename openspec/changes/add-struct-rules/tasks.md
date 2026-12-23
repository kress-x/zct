# Tasks

Built after `fix-false-alarms`, whose field writes it needs.

## 1. What a caller knows about a local

- [x] 1.1 Prove a precondition about `self` from what is known of the local (design D4); verify with cases for the spec's first scenario and a buggy twin
- [x] 1.2 Take the callee's `ensures` about `self` as a fact after the call; verify with cases for the other scenarios, among them the path where the callee returned an error
- [x] 1.3 Check `evidence/stack_by_hand.zig.txt`; verify that it has no error and that the version with `self.len += 2` has one. If it still has errors, stop here and show Chris why
- [x] 1.4 Verify that `mise run ci` passes, that `zig build bench` stays within its budget, and that no error is added on zct's own source and in Zig's library

## 2. Struct rules

- [x] 2.1 Read `invariant` before a struct, with its errors for a missing capture and for a struct zct reads no rule for; verify with cases
- [x] 2.2 Add the rule to the struct's type (design D2); verify with cases for each scenario on relying on it
- [x] 2.3 Prove the rule for literals and after field writes (design D3); verify with cases for each scenario, each with a buggy twin that also fails when Zig runs it
- [x] 2.4 Break the closing of an open value in at least 10 ways on purpose; verify that a test notices each one that lets a broken value pass
- [x] 2.5 Name unchecked functions that assign a field of the rule; verify with a case and the summary line
- [x] 2.6 Cover the rules in the laws digest and in `zct laws`; verify with the digest tests
- [x] 2.7 Describe struct rules in the README with an example that a case checks, and add a buggy and a fixed file to `examples/bugs/`; verify that `mise run ci` passes

## 3. Integration

- [x] 3.1 Put rules on two structs of zct's own source; verify that they remove more errors than they add, and write the numbers into design.md
- [x] 3.2 Measure zct's own source without struct rules, five runs before and after; verify that it takes at most 5% more time
- [x] 3.3 Verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
