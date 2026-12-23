# Tasks

Built after `fix-false-alarms`, whose check for impossible paths it uses.

## 1. Suggestions

- [x] 1.1 Guess conditions from an unproven claim (design D2); verify with unit tests for each form, among them a sum, a difference, an unwrap and a claim about a local
- [x] 1.2 Check a function again in memory with a guess in front of its body, and refuse one that adds an error, may trap or cannot be met (design D3); verify with cases for each scenario of the spec, among them `assert(false)`
- [x] 1.3 Add `zct suggest` with notes for callers and its last line; verify with command tests for its output, its exit codes, `--jobs 1` against all cores, and `--expect-digest` as a bad argument
- [ ] 1.4 Run it on zct's own source, apply each suggestion in a copy, and check the copy; verify that every error it claims to remove is gone, that Zig still compiles the copy, that at least one error in ten got a suggestion, and that the run takes at most 30 s, written into design.md
- [x] 1.5 Describe the command in the README; verify that the commands there run as written, that `mise run ci` passes and that `zig build bench` stays within its budget

## 2. Compile log

- [x] 2.1 Read `@compileLog` in ghost code and print what is known (design D4); verify with cases for each scenario of the spec, and that a file gives the same other errors with the log as without
- [x] 2.2 Describe it in the README with an example that a case checks; verify that `mise run ci` passes

## 3. Integration

- [x] 3.1 Verify that `zct check` gives the same bytes as before on `tests/cases`, `examples` and zct's own source, and takes as long, five runs each; and that `zig build test` passes on klap1-mac and klap0-devuan
