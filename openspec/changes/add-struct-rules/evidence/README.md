# A stack with its rule written by hand, 2026-12-23

- `stack_plain.zig.txt`: no rules. zct reports 3 errors, all for `self.len` against `self.buf.len`.
- `stack_by_hand.zig.txt`: the rule as an `assert` and an `ensures` in each method, plus a struct that holds a stack and a function that uses one. The code is right, and zct reports 8 errors: 2 in the methods, after field writes, and 6 at calls that pass `&s` or in the struct around it.
- With the field writes of `fix-false-alarms`, the 2 are gone and the 6 stay.
- With `self.len += 2` in place of `self.len += 1`, zct reports the broken `ensures` before and after that fix.
