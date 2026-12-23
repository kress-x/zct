# How often a guessed rule works, 2026-12-23

`suggest.py` ran on zct's own source with every function checked, against `27ef589` with the prototype of `fix-false-alarms` and a debug note that prints each claim as the solver sees it. For every second or so of the 1,128 errors (528), it put a guessed `assert` at the start of the function, or a loop `invariant` before the loop around the error, ran zct on the file again, and kept the first guess that removed the error and added none in the function. Errors at callers were counted, not refused. `tally.py` then left out `assert(false)` and guesses that name a local.

- 214 guesses passed: 152 were `assert(false)`, and 62 were usable.
- The usable ones gave callers a median of 1 new error.
- No loop invariant passed. They were tried only where no `assert` before them had passed.
- Not checked: whether Zig compiles each of the 62. `tally.py` only compares names.
- It took 7.5 minutes on 10 threads, since each guess checked a whole file.

# The command, 2026-12-23

- `apply.py` applies each suggestion alone in a copy, checks the copy, and compares the errors that are gone and the new ones with what the notes say. Then it applies all of them. First run: 122 of 127 right. In the other 5 the notes named a call that would not fail: zct treated the guess like ghost code there. Fixed: 127 of 127, and 96 of 96 for the final version.
- `dyn.py` builds zct with each suggestion as a test that reports instead of stopping, runs it on its own source, its cases and 12 files of Zig's library (40 for the first version), and lists the suggestions that were false for some call: 14 of 111 for the first version, 0 of 82 for the final one.
- All 96 together leave none of the errors they name, but add 404 distinct errors at calls: a rule moves the duty to the callers, which need rules of their own.
- TigerBeetle, the same 131 files as in `fix-false-alarms`: 268 suggestions for 284 of 2,824 errors, in 48 s for one run of zct per file. They were not applied or run. Examples: `assert(message.references <= 4294967294);`, `assert(process.state == .prepare);`, `assert(delta == 0 or screen.cursor_column > 0);`.
