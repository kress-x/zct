# Tasks

## 1. Compile-time conditions

- [ ] 1.1 Work out conditions about the target, and add `--target` (design D1); verify with a case for each scenario
- [ ] 1.2 Try unknown conditions with one value per function (design D2) and measure zigimg and ghostty; verify by five runs each in the design, and stop to show Chris if one takes over 1.5 times the instructions
- [ ] 1.3 Build it, with `errdefer comptime unreachable`; verify with a case for each scenario

## 2. Values

- [ ] 2.1 Read floats and bit casts; verify with a case for each scenario
- [ ] 2.2 Read `xs.ptr`, captures by pointer and of the tag, and assignments to a payload's parts; verify with a case for each scenario
- [ ] 2.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Pointer casts

- [ ] 3.1 Add `ignore cast` with its notes, count and digest (design D3); verify with a case for each scenario of the four specs
- [ ] 3.2 Extend the random test of facts to writes through a cast pointer; verify that it fails when zct is changed not to forget memory there

## 4. Integration

- [ ] 4.1 Check the six projects; verify that at most 2,000 places are left, that no run crashes, and that the limits of the design hold, five runs each
- [ ] 4.2 Read 30 of the new ownership errors; verify that at most 10 are false, and write them into `evidence/`
- [ ] 4.3 Update the README's list of what zct cannot read; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
