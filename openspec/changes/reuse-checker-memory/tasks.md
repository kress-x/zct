# Tasks

The prototype is `prototype.patch`, next to this file, against `7ef2fdc`. It shows what works; the code here is written and reviewed anew, one step at a time.

## 1. Memory

- [ ] 1.1 Give the prover an arena of its own that is emptied after each proof (D1); verify that peak memory on zct's own source falls below 3 GB with the same output
- [ ] 1.2 Move the arrays with an entry for each term out of the function's arena, and keep them and the arena for the next function (D5, D6); verify with the debug allocator in `zig build test` that nothing leaks
- [ ] 1.3 Make `Value` 32 bytes and give each constant and leaf one value and one term (D4, D5, D6); verify by a compile-time check of the size and by the same output
- [ ] 1.4 Add a test that checks a small file alone and after a larger one, and compares its messages; verify that it fails when the kept values are not cleared between functions
- [ ] 1.5 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Work done twice

- [ ] 2.1 Keep the last value of each term and make one value for a call (D3, D4); verify with a unit test that the same term in two environments gives two values, and by the same output
- [ ] 2.2 Skip facts that say nothing and stop clearing every atom (D2); verify with a unit test that a contradiction among other facts is still found
- [ ] 2.3 Add the short paths for small numbers (D8); verify with unit tests at the limits of 64 bits and just past them
- [ ] 2.4 Skip implied arguments (D7); verify with a unit test for each built-in in the list, and with one where slices of two types keep the counterexample they have today
- [ ] 2.5 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Integration

- [ ] 3.1 Compare the output of zct at `7ef2fdc` and after this change on zct's own source, `tests/cases/`, `examples/` and 18 standard library files; verify that all bytes are the same
- [ ] 3.2 Verify the requirements of specs/check-memory on klap1-mac, five runs each in turn, and write the numbers into design.md
- [ ] 3.3 Run `zig build compare`, and verify that the comparison with the interaction-net evaluator still finds no wrong result
- [ ] 3.4 Verify that `mise run ci` passes, `openspec validate --all --strict` included

## Workflow follow-up

- Settle the provisional names with Chris before archive.
- Archive after `add-zct-v1` and before `add-escalation-engine`.
