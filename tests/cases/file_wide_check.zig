//! A `check` at the top of a file checks every function in it against the
//! default contract: no integer overflow, no division by zero.
//@ check
const std = @import("std");

/// The textbook bug: the sum overflows when both are large.
fn average(a: u32, b: u32) u32 {
    // expect: 9:15: error: cannot prove a + b <= 4294967295 (u32 overflow)
    return (a + b) / 2;
}

fn sum(a: u8, b: u8) u8 {
    // expect: 14:14: error: cannot prove a + b <= 255 (u8 overflow)
    return a + b;
}

/// The sum is a `u8`, so it overflows before it widens to the result.
fn wideSum(a: u8, b: u8) u16 {
    // expect: 20:14: error: cannot prove a + b <= 255 (u8 overflow)
    return a + b;
}

fn half(a: u32) u32 {
    return a / 2;
}

fn ratio(a: u32, d: u32) u32 {
    // expect: 29:14: error: cannot prove d != 0 (division by zero)
    return a / d;
}

/// The quotient is at most `a`, so adding 1 to it cannot overflow unless
/// `a` is the maximum.
fn halfPlusOne(a: u8) u8 {
    return a / 2 + 1;
}

/// A signed sum can leave its range at either end.
fn signedSum(a: i8, b: i8) i8 {
    // expect: 42:14: error: cannot prove a + b <= 127 (i8 overflow)
    // expect: 42:14: error: cannot prove a + b >= -128 (i8 overflow)
    return a + b;
}

const Counter = struct {
    fn next(n: u64) u64 {
        // expect: 48:18: error: cannot prove n + 1 <= 18446744073709551615 (u64 overflow)
        return n + 1;
    }
};

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(2, average(1, 3));
    try std.testing.expectEqual(3, sum(1, 2));
    try std.testing.expectEqual(3, wideSum(1, 2));
    try std.testing.expectEqual(2, half(4));
    try std.testing.expectEqual(2, ratio(4, 2));
    try std.testing.expectEqual(128, halfPlusOne(255));
    try std.testing.expectEqual(-3, signedSum(-1, -2));
    try std.testing.expectEqual(2, Counter.next(1));
}
