# Tasks

## 1. Where the time and memory go

- [x] 1.1 Measure time and peak memory again once `reuse-checker-memory` has landed, which found what held the 6.6 GB and fixes it; verify by the new numbers, written into design.md
- [x] 1.2 Find why `loop` in `src/translate.zig` takes a third of all function time, and fix it if the cause is in zct and not in the size of the function; verify by its time before and after, written into design.md
- [x] 1.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. All cores

- [x] 2.1 Measure what `Io.Group.concurrent` costs per thread on klap1-mac and klap0-devuan; verify by a small program's output, written into design.md
- [x] 2.2 Check each function into its own buffers and merge them in source order, instances in rounds, still on one thread; verify that every case file gives the same bytes as before
- [x] 2.3 Make `Units` and `src/timing.zig` safe for several threads, start workers after the escalation time, and add `--jobs`; verify with tests for a small run, a large one, `--jobs 1`, a bad value, and a system that refuses threads
- [x] 2.4 Add a test that checks every case file and example with 1, 2 and 8 threads, with an escalation time of zero, and compares the bytes; verify that it fails when the merge order is broken on purpose
- [x] 2.5 Repeat the large check 50 times with all cores; verify that all outputs are the same
- [x] 2.6 Verify the speed and memory requirements on klap1-mac, five runs each, and write the numbers into design.md
- [x] 2.7 Describe `--jobs` in the README; verify that the commands there run as written, and that `mise run ci` and `zig build bench` pass

## 3. Proof goals of one function

- [x] 3.1 Not built, since it could not take 20% off once its own costs are counted, by the numbers in design D5. The plan was: build a prototype that solves the goals of a long function on several cores (design D5), and measure the large run; keep it if it takes at least another 20% off, otherwise remove it; verify by the numbers in design.md
- [x] 3.2 Not needed, since 3.1 was not built. The plan was: if it stays, extend the tests of 2.4 and 2.5 to it; verify that they pass

## 4. The GPU test, kept for later

- [x] 4.1 Move the CUDA checker, its C twin and the results of 2026-12-23 to `experiments/gpu/`, with a short README on how to run them and the condition of design D7; verify that the C twin builds on klap1-mac and gives 58,333 of 100,000

## 5. Integration

- [x] 5.1 Verify that `zig build test` passes on klap1-mac and klap0-devuan, and that the consumer project still fails on a seeded bug and passes without it
- [x] 5.2 Verify that `mise run ci` passes, `openspec validate --all --strict` included

## Workflow follow-up

- Settle the provisional names with Chris before archive.
- Archive after `add-zct-v1` and `reuse-checker-memory`.
