# How often a guessed rule works, 2026-12-23

`suggest.py` ran on zct's own source with every function checked, against `27ef589` with the prototype of `fix-false-alarms` and a debug note that prints each claim as the solver sees it. For every second or so of the 1,128 errors (528), it put a guessed `assert` at the start of the function, or a loop `invariant` before the loop around the error, ran zct on the file again, and kept the first guess that removed the error and added none in the function. Errors at callers were counted, not refused. `tally.py` then left out `assert(false)` and guesses that name a local.

- 214 guesses passed: 152 were `assert(false)`, and 62 were usable.
- The usable ones gave callers a median of 1 new error.
- No loop invariant passed. They were tried only where no `assert` before them had passed.
- Not checked: whether Zig compiles each of the 62. `tally.py` only compares names.
- It took 7.5 minutes on 10 threads, since each guess checked a whole file.
