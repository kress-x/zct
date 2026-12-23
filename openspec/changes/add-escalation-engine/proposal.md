# Proposal

## Why

zct checks everything on one core. Its own source, with every function checked, takes about 4 seconds that way on klap1-mac, on a machine with 12 cores. Chris asked for "some sort of escalation engine" after measurements on 2026-12-23 showed that small work is fastest on one core and that only large work repays the cost of going wider.

## What Changes

- zct starts every run on one core, as today. A run that is still checking after a few milliseconds, with functions left, moves to all cores.
- The output is the same, byte for byte, on one core and on many, so nothing about a verdict depends on the machine.
- `zct check --jobs <n>` limits the cores. `--jobs 1` keeps zct on one.
- A function that holds up the others may have its proof goals solved on several cores, if a measurement in this change shows that it pays.
- The GPU and HVM1 are not built. The design records what was measured, and the result that would bring each back. The GPU test program moves into the repository, so that the result can be checked again.

## Capabilities

### New Capabilities

- `escalation`: when zct uses more than one core, the guarantee that this changes no output, `--jobs`, and the speed it must reach.

### Modified Capabilities

None. `add-zct-v1` is not archived yet, so the project has no main specs, and this change alters none of that change's requirements.

Names Claude picked are provisional; design.md lists them under Provisional names. "Escalation engine" is Chris's.

## Impact

- `src/cli.zig`, `src/translate.zig` and `src/timing.zig` change most. `src/check.zig`, `src/arith.zig` and `src/core.zig` change only if proof goals are split.
- No new dependency: threads come from Zig's standard library.
- `experiments/gpu/` is new and is no part of zct's build.
- The borrow rule's settings, a revision of `add-zct-v1` that waits for Chris's approval, touch `src/cli.zig` too and go first.
