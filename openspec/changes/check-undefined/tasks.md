# Tasks

## 1. Locals

- [ ] 1.1 Mark undefined locals and their fields, and report reads of them (design D1); verify with a case for each scenario of the first two requirements
- [ ] 1.2 Count memory handed to a call, and arrays, as the spec says; verify with a case for each scenario
- [ ] 1.3 Keep the mark over loops (design D2); verify with a case for each scenario, and that zct reports the read behind `evidence/jpeg_crash.zig.txt`
- [ ] 1.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Allocations and integration

- [ ] 2.1 Mark new allocations (design D3); verify with a case for each scenario
- [ ] 2.2 Check the six projects; verify that the zigimg and ghostty bugs are named, that at most 10 reports are false, and that each project takes at most 1.1 times the instructions, five runs each
- [ ] 2.3 Write each new report and its verdict into `evidence/`; verify that none is left without one
- [ ] 2.4 Replace the first gap in the README's list with what stays unseen; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
