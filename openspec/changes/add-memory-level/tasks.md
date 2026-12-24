# Tasks

## 1. The level

- [ ] 1.1 Test which claims of zct trap in Debug and ReleaseSafe, with a program for each; verify by a table in `evidence/`
- [ ] 1.2 Add `--only memory` (design D1 and D2); verify with a case for each scenario
- [ ] 1.3 Add `--all`; verify with a case for its scenario, and one for a file reached by an import
- [ ] 1.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Strict

- [ ] 2.1 Add `--strict`; verify with a case for each scenario
- [ ] 2.2 Print what a clean run means; verify with a case for each scenario
- [ ] 2.3 Require `@memcpy` not to overlap; verify with a case for each scenario

## 3. Integration

- [ ] 3.1 Write a random test that makes programs with allocations, lists and slices, runs those that pass `--only memory --strict` under Zig's safe allocator, and compares; verify 4,000 programs without a memory bug, and that it fails when a check is taken out of zct
- [ ] 3.2 Check the six projects at the level, with and without `--strict`; verify the time against the full check, five runs each, and write the counts into `evidence/`
- [ ] 3.3 Compare the level with Rust: write ten small bugs in both languages, and note what each tool says; verify by the table in the README
- [ ] 3.4 Put the level first in the README; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
