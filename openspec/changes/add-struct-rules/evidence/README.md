# A stack with its rule written by hand, 2026-12-23

- `stack_plain.zig.txt`: no rules. zct reports 3 errors, all for `self.len` against `self.buf.len`.
- `calls_fuzz.py`: random callers, see below.
- `stack_by_hand.zig.txt`: the rule as an `assert` and an `ensures` in each method, plus a struct that holds a stack and a function that uses one. The code is right, and zct reports 8 errors: 2 in the methods, after field writes, and 6 at calls that pass `&s` or in the struct around it.
- With the field writes of `fix-false-alarms`, the 2 are gone and the 6 stay.
- With `self.len += 2` in place of `self.len += 1`, zct reports the broken `ensures` before and after that fix.

## After task group 1, same day, klap1-mac

- `stack_by_hand.zig.txt`: no error. With `self.len += 2`: 2 errors, the overflow and the broken `ensures`.
- `python3 calls_fuzz.py <zct> <seed> <files>` writes callers that call 17 functions with contracts on locals, their fields, elements, and pointers to them, with random asserts in between. It deletes each line that zct has an error for until none is left, and runs the rest with 20 inputs. Whatever is left must hold. 5,280 callers with 23,386 lines with an assert: 0 failed.
- The first version of that script took the address of every local first and passed two builds that were wrong on purpose. As it is now it catches both: 26 of 400 callers fail for a build that forgets that the call changed the local, and 7 of 400 for one that believes the promise after an error.
- Zig's library (9,363 errors) and zct's own source (1,219): the same errors before and after. TigerBeetle (3,485) lost one, `prepare_timestamp <= prepare_timestamp`, which was false. Its notes name `self.*.metrics.flush_ticks` where they said `&self.metrics.*.flush_ticks`.
- Time, five runs, one thread: own source 2.78 to 2.79 s before, 2.78 to 2.80 s after; `std/crypto/aes/soft.zig` 5.23 to 5.30 s and 5.21 to 5.32 s.

## After task group 2, same day

- `run_broken.zig` runs each buggy twin of `tests/cases/struct_rules_broken.zig`: all 26 trap, and the control does not.
- `python3 rules_fuzz.py <zct> <seed> <files>` writes functions that change values of three structs with rules through locals, elements, pointers that may be equal, linked nodes, optionals, variables of the file and calls. It deletes each line that zct has an error for, and runs the rest 400 times with random values that meet their rules. Nothing may trap, and every value must meet its rule at the end. 4,800 functions with 117,444 lines kept and 26,683 taken out: 0 failed.
- Its first version, with no failure in 4,000 functions, had missed two holes. Reading the code for a build broken on purpose showed the first: a run of assignments through a pointer in memory (`l.next.low = 9; l.next.next = other; l.next.high = 20;`) was proven for the wrong node. The values that the test wrote could not show it, and now can: 5 of 1,600 functions fail for the build before the fix. The new version then found the second by itself: after a call of a trusted function whose `ensures` contradicts the rule, zct took both as facts.

Builds of zct that are wrong on purpose, and how many of 1,600 random functions fail for each:

| Wrong on purpose | Functions that fail |
|---|---|
| A run goes on over a call | 1 |
| A run goes on through a pointer in memory | 15 |
| A run goes on whatever comes next | 4 |
| zct relies on rules while a value is open | 419 |
| The last assignment of a run claims nothing if the rule does not name its field | 107 |
| An open value counts as closed after the paths of a condition part | 26 |
| A run goes on past the end of a loop's body | 181 |
| No claim after an assignment in memory | 1,102 |
| No claim after one to an element | 75 |
| No claim after one to a variable of a file | 51 |
| No claim at a struct literal | 147 |
| No claim after a call that got a field's address | 310 |
| That claim is left out when the callee fails | 31 |
| After such a call, zct keeps what it knew of a field that the callee also got | 26 |
| An address of a field that code keeps is allowed | 82 |
| No claim at the first use of an `undefined` local | 209 |
| That claim leaves out structs inside | 6 |
| A method call on the right of an assignment is no first use | 0, but a case has it |
| Only the inner struct of an assignment is claimed | 48 |
| Only the outer one | 247 |
| Only the first of several rules | 279 |
| The claim is left out for a callee whose result is known to be an error | 0: no code gets there, in our cases, source or random functions |

Without struct rules in the code, against commit `1441b29`:

- zct's own source (1,219 errors), Zig's library (9,363) and TigerBeetle (3,484): the same errors, no crash.
- Time, five runs, one thread: own source 2.76 to 2.79 s before, 2.77 to 2.82 s after; `std/crypto/aes/soft.zig` 5.12 to 5.19 s and 5.15 to 5.23 s; `std/zig/parser_generated_oracle.zig` 0.55 s in every run.
