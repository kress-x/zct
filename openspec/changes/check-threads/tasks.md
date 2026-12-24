# Tasks

## 1. Prototype

- [ ] 1.1 Add accesses and held locks to the summaries, outside of the repository; verify that it lists the race of `evidence/threads.zig.txt`
- [ ] 1.2 Run it on the five projects and read 30 of its reports; verify by the list in `evidence/`, show it to Chris, and stop if over half are false

## 2. Starts and locks

- [ ] 2.1 Make threads, futures and groups resources that borrow (design D1); verify with a case for each scenario of the first two requirements
- [ ] 2.2 Follow locks and their release; verify with a case for each scenario
- [ ] 2.3 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 3. Races

- [ ] 3.1 Compare the accesses of code that may run at once (design D2); verify with a case for each scenario of "Shared memory" and "Locks guard fields"
- [ ] 3.2 Add `//@ shared`, in the laws digest too (design D3); verify with a case for each scenario
- [ ] 3.3 Forget facts about shared memory at locks; verify with a case for each scenario, and with a random test that runs two threads
- [ ] 3.4 Verify that `mise run ci` passes and `zig build bench` stays within its budget

## 4. Integration

- [ ] 4.1 Read 30 random thread errors on the five projects; verify that at most 10 are false, and that the design's limits hold, five runs each
- [ ] 4.2 Run the tests of zct itself, which starts threads, under zct and ThreadSanitizer; verify that both agree
- [ ] 4.3 Update the README; verify that `mise run ci` passes on klap1-mac and `zig build test` on klap0-devuan
