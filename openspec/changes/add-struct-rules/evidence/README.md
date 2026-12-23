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
- Zig's library (9,363 errors), zct's own source (1,219) and TigerBeetle (3,484): the same errors before and after. Notes on TigerBeetle name `self.*.metrics.flush_ticks` where they said `&self.metrics.*.flush_ticks`.
- Time, five runs, one thread: own source 2.78 to 2.79 s before, 2.78 to 2.80 s after; `std/crypto/aes/soft.zig` 5.23 to 5.30 s and 5.21 to 5.32 s.
