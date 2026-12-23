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

# The compile log, 2026-12-23

- `logs.py` puts compile logs of names in scope at random places of each file and compares every other message, notes too, with those without logs. Ten runs on zct's own source, 32,556 logs: none of 4,973 messages changes. TigerBeetle, 3,708 logs: none of 16,907. Before that, 18 notes in one function changed in most runs, because each log counted as a statement and zct merges paths after 200 of them.
- `dynlog.py` compiles what the logs say into zct as tests that report instead of stopping, and runs that zct on its own source, its cases and 25 files of Zig's library. Notes with a call or `(earlier)` in them are left out, and so are those that Zig cannot compile there. First version: 49 of 1,935 false, such as `down == down + 1` after `down += 1`, where the right one is the old value. Now, in three runs: 9 of 4,290, all about `last == i -| max_parts` after `i` changed, since zct cannot read `-|` and prints its source.
- An error's notes name old values in the same way: `known facts: start == p.*.pos` may be about the `pos` of before a write. No claim depends on it, only what a reader makes of the note. Not changed here.
- The output of `zct check` is the same bytes as before on the 106 cases and examples, zct's own source, three folders of Zig's library and TigerBeetle. Five runs each: own source 2.72–2.78 s on one thread before and 2.74–2.80 s now, `soft.zig` 5.09–5.12 s and 5.13–5.16 s, `parser_generated_oracle.zig` 0.55 s both.
- `zig build test` passes on klap1-mac and klap0-devuan.
