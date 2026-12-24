# Tasks

## 1. Lists and slices

- [ ] 1.1 Give containers a cell for their items and let stored resources join it (design D1); verify with a case for each scenario of the first requirement but the map's
- [ ] 1.2 End the items in loops (design D2); verify with a case for each scenario
- [ ] 1.3 Hand over or drop items in calls, and read the `deinit` of the type that holds a container; verify with a case for each scenario
- [ ] 1.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Maps

- [ ] 2.1 Add contracts for the hash maps of the standard library; verify each against its source, and with cases for the map scenario, `getOrPut`, iterators and `fetchRemove`

## 3. Fields that lose their value

- [ ] 3.1 Count what the rule would report on the six projects, and read 30 of them; verify by the list in `evidence/`, and stop to show Chris if over a third are false
- [ ] 3.2 Report them (design D3); verify with a case for each scenario

## 4. Integration

- [ ] 4.1 Check the programs of `evidence/`; verify that each bug is reported and `itemsRight` is clean
- [ ] 4.2 Read 30 of the new errors on the six projects; verify that at most 10 are false, and that each project takes at most 1.2 times the instructions, five runs each
- [ ] 4.3 Take the closed gaps out of the README; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
