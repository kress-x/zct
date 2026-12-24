# Tasks

## 1. Unread constructs

- [x] 1.1 End only the path at an unread construct (design D1), with no ownership errors in that function (D2); verify with a case for each scenario of the spec
- [x] 1.2 Check the six projects of the trial at their commits; verify that no run crashes, that no error zct reports today is gone, and that each project takes at most twice the time and memory, five runs each
- [x] 1.3 Run `replay.py`; verify that zct finds the 19 past bugs it finds today and the 4 that the prototype adds
- [x] 1.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 2. False alarms

- [x] 2.1 Tell a value from the allocation it is in (design D3); verify with a case for each scenario of the spec
- [x] 2.2 Find why an error named through its set is not an error path, and fix it; verify with a case for each scenario of the spec
- [x] 2.3 Compare the ownership errors on the six projects before and after; verify by reading each that is gone that it was false, and that the four leaks of the trial are still reported
- [x] 2.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Contracts

- [x] 3.1 Add the functions of the spec to the table (design D4); verify with a case for each scenario
- [x] 3.2 Test each contract against Zig's own function on at least 100,000 random inputs, empty slices and start positions past the end included; verify that none is broken, and that the test fails when a contract is made wrong on purpose
- [x] 3.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 4. Integration

- [x] 4.1 Check the six projects again; verify that the 13 crashes and 4 leaks of the trial are still reported, and write the errors before and after into `evidence/`
- [x] 4.2 Say in the README what zct reports of a function with an unread construct; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
