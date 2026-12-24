# Tasks

## 1. The borrow rule

- [ ] 1.1 Find every fact that relies on a borrowed owner not changing; verify by a random test of facts across changes to another field, and write the result into the design
- [ ] 1.2 Report only changes that end the memory, and add `--borrows all` (design D1); verify with a case for each scenario of both specs
- [ ] 1.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Functions that are not checked

- [ ] 2.1 Measure what translating the reached library functions costs on the six projects; verify by five runs each, written into the design, and stop to show Chris if it is over 1.5 times the instructions
- [ ] 2.2 Work out their summaries (design D2); verify with a case for each scenario
- [ ] 2.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Arenas, literals and handles

- [ ] 3.1 Find arenas through the callers (design D3); verify with a case for each scenario
- [ ] 3.2 Hand over the parts of a literal or block at its end (design D4); verify with a case for each scenario
- [ ] 3.3 Let copied handles borrow nothing; verify with a case for the scenario

## 4. Integration

- [ ] 4.1 Replay the past bugs and the trial's; verify that each ownership bug zct names today is still named
- [ ] 4.2 Draw 30 of the errors that are left, with a new seed, and read each; verify that at most 10 are false, and write them into `evidence/`
- [ ] 4.3 Update the README's Memory section and gaps; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
