# Tasks

## 1. Reading more code

- [x] 1.1 Read the built-ins and `comptime` blocks of the spec (design D2); verify with a case for each scenario and one for a local that holds a type
- [x] 1.2 Read fields outside the table, with `arena.state` as a move (design D6); verify with a case for each scenario of both specs
- [x] 1.3 Give arrays the lengths that std names (design D4); verify with a case for each scenario
- [ ] 1.4 Translate a labeled switch with `continue` as a loop (design D3); verify with a case for each scenario
- [ ] 1.5 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. Borrows in literals

- [ ] 2.1 Unite the loans of a value's parts when it is stored (design D5); verify with a case for each scenario
- [ ] 2.2 Compare the ownership errors on the six projects before and after; verify by reading each new one, and write into `evidence/` which are false
- [ ] 2.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Generic functions without a caller

- [ ] 3.1 Check each once with opaque types (design D1); verify with a case for each scenario
- [ ] 3.2 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 4. Integration

- [ ] 4.1 Replay the 50 past bugs; verify that zct finds the 23 of today and the six the design names, each gone after its fix
- [ ] 4.2 Check the six projects; verify that no run crashes, that the 13 crashes and 4 leaks of the trial are still reported, and that each takes at most 1.5 times the instructions and memory, five runs each
- [ ] 4.3 Say in the README what zct does with generic functions without a caller, and to give it all files of a project; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
