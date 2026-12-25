# Tasks

## 1. What ends a borrow

- [x] 1.1 Give each change a harm, and report a conflict only for what design D1 says; verify with a case for each scenario of "What ends a borrow" and with `evidence/stale.zig.txt`
- [x] 1.2 Count doubts and add `--doubts` (design D3); verify with tests for each scenario of "Doubts", of the CLI and of the summary line
- [x] 1.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Functions that are not checked

- [x] 2.1 Work out their harms from their source (design D2), and measure the cost on the six projects; verify with a case for each scenario, and stop to show Chris if it is over 1.5 times the instructions
- [x] 2.2 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Arenas, literals and handles

- [x] 3.1 Find arenas through the callers (design D4); verify with a case for each scenario
- [x] 3.2 Hand over the parts of a literal or block at its end (design D5); verify with a case for each scenario
- [x] 3.3 Let copied handles borrow nothing; verify with a case for the scenario
- [x] 3.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 4. Integration

- [ ] 4.1 Replay the past bugs and the trial's; verify that each ownership bug zct names today is still named
- [ ] 4.2 Plant bugs of each kind in the six projects and count errors, doubts and misses; verify that each miss is named with its cause in `evidence/`
- [ ] 4.3 Draw 30 of the errors that are left, with a new seed, and read each; verify that at most 10 are false, and write them into `evidence/`
- [ ] 4.4 Update the README's Memory section and gaps; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
