//! The facts print a value in full up to a length, and only its outer parts
//! past it.
//@ check
const std = @import("std");

fn short(a: u64) u64 {
    // expect: 13:14: error: cannot prove c + 1 <= 18446744073709551615 (u64 overflow)
    // expect: 13:14: note: known facts: a >= 0, a <= 18446744073709551615, a & 5 >= 0, a & 5 <= 18446744073709551615, a & 5 <= a, a & 5 <= 5, a ^ (a & 5) >= 0, a ^ (a & 5) <= 18446744073709551615, a ^ (a & 5) <= a + a & 5, b & 5 >= 0, b & 5 <= 18446744073709551615, b & 5 <= a ^ (a & 5), b & 5 <= 5, b ^ (b & 5) >= 0, b ^ (b & 5) <= 18446744073709551615, b ^ (b & 5) <= a ^ (a & 5) + b & 5
    // expect: 13:14: note: the facts allow b ^ (b & 5) = 18446744073709551615, a ^ (a & 5) = 18446744073709551615, b & 5 = 0, a = 18446744073709551615, a & 5 = 0
    // expect: 13:14: note: to fix: assert a bound at the start of the function, or use '+%'
    const b = a ^ (a & 5);
    const c = b ^ (b & 5);
    return c + 1;
}

fn long(a: u64) u64 {
    // expect: 26:14: error: cannot prove f + 1 <= 18446744073709551615 (u64 overflow)
    // expect: 26:14: note: known facts: a >= 0, a <= 18446744073709551615, a & 5 >= 0, a & 5 <= 18446744073709551615, a & 5 <= a, a & 5 <= 5, a ^ (a & 5) >= 0, a ^ (a & 5) <= 18446744073709551615, a ^ (a & 5) <= a + a & 5, b & 5 >= 0, b & 5 <= 18446744073709551615, b & 5 <= a ^ (a & 5), b & 5 <= 5, b ^ (b & 5) >= 0, b ^ (b & 5) <= 18446744073709551615, b ^ (b & 5) <= a ^ (a & 5) + b & 5, c & 5 >= 0, c & 5 <= 18446744073709551615, c & 5 <= b ^ (b & 5), c & 5 <= 5, c ^ (c & 5) >= 0, c ^ (c & 5) <= 18446744073709551615, c ^ (c & 5) <= b ^ (b & 5) + c & 5, d & 5 >= 0, d & 5 <= 18446744073709551615, d & 5 <= c ^ (c & 5), d & 5 <= 5, d ^ (d & 5) >= 0, d ^ (d & 5) <= 18446744073709551615, d ^ (d & 5) <= c ^ (c & 5) + d & 5, e & 5 >= 0, e & 5 <= 18446744073709551615, e & 5 <= d ^ (d & 5), e & 5 <= 5, e ^ (e & 5) >= 0, e ^ (e & 5) <= 18446744073709551615, e ^ (e & 5) <= d ^ (d & 5) + e & 5
    // expect: 26:14: note: the facts allow e ^ (e & 5) = 18446744073709551615, d ^ (d & 5) = 18446744073709551615, e & 5 = 0, c ^ (c & 5) = 18446744073709551615, d & 5 = 0, b ^ (b & 5) = 18446744073709551615, c & 5 = 0, a ^ (a & 5) = 18446744073709551615, b & 5 = 0, a = 18446744073709551615, a & 5 = 0
    // expect: 26:14: note: to fix: assert a bound at the start of the function, or use '+%'
    const b = a ^ (a & 5);
    const c = b ^ (b & 5);
    const d = c ^ (c & 5);
    const e = d ^ (d & 5);
    const f = e ^ (e & 5);
    return f + 1;
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(3, short(7));
    try std.testing.expectEqual(3, long(7));
}
