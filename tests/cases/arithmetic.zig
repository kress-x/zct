//! The obligations of integer arithmetic: each result must fit its type,
//! a divisor must not be 0, a signed division must not divide the minimum
//! by -1, and a cast must fit its target. Wrapping operators and
//! `@truncate` have none, and are exact modular arithmetic. Provisional
//! name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// Nothing bounds `a + b` before it is halved.
fn average(a: u32, b: u32) u32 {
    // expect: 13:15: error: cannot prove a + b <= 4294967295 (u32 overflow)
    return (a + b) / 2;
}

/// The sum of two `u16` values fits a `u32`.
fn averageSmall(a: u16, b: u16) u32 {
    const x: u32 = a;
    return (x + b) / 2;
}

fn difference(a: u32, b: u32) u32 {
    // expect: 24:14: error: cannot prove a - b >= 0 (u32 overflow)
    return a - b;
}

fn distance(a: u32, b: u32) u32 {
    if (a < b) return b - a;
    return a - b;
}

fn product(a: u32, b: u32) u32 {
    // expect: 34:14: error: cannot prove a * b <= 4294967295 (u32 overflow)
    return a * b;
}

fn double(x: u8) u8 {
    if (x > 127) return 0;
    return x * 2;
}

/// The minimum of `i8` has no negation.
fn opposite(x: i8) i8 {
    // expect: 45:12: error: cannot prove -x <= 127 (i8 overflow)
    return -x;
}

fn oppositeOrZero(x: i8) i8 {
    if (x == -128) return 0;
    return -x;
}

fn takeAway(a: u8, b: u8) u8 {
    // expect: 56:7: error: cannot prove r - b >= 0 (u8 overflow)
    var r = a;
    r -= b;
    return r;
}

fn takeAwaySome(a: u8, b: u8) u8 {
    var r = a;
    if (b > r) return 0;
    r -= b;
    r *= 1;
    return r;
}

/// Wrapping operators have no obligation.
fn mix(a: u8, b: u8) u8 {
    return (a +% b) *% 3 -% 1;
}

/// `+%` is exact: 255 wraps to 0.
fn successor(a: u8) u8 {
    const s = a +% 1;
    if (a == 255) assert(s == 0);
    return s;
}

/// `@truncate` keeps the low bits, which are the value when it fits.
fn low(x: u16) u8 {
    const y: u8 = @truncate(x);
    if (x < 256) assert(y == x);
    return y;
}

fn ratio(a: u32, d: u32) u32 {
    // expect: 89:14: error: cannot prove d != 0 (division by zero)
    return a / d;
}

fn ratioOrZero(a: u32, d: u32) u32 {
    if (d == 0) return 0;
    return a / d;
}

fn remainder(a: u32, d: u32) u32 {
    // expect: 99:14: error: cannot prove d != 0 (division by zero)
    return a % d;
}

/// The remainder is less than the divisor.
fn lastDigit(a: u32) u8 {
    return @intCast(a % 10);
}

fn floorRatio(a: i32, d: i32) i32 {
    // expect: 110:12: error: cannot prove d != 0 (division by zero)
    if (a == -2147483648) return 0;
    return @divFloor(a, d);
}

/// The minimum divided by -1 does not fit an `i32`.
fn truncRatio(a: i32, b: i32) i32 {
    // expect: 117:12: error: cannot prove a != -2147483648 or b != -1 (i32 overflow)
    if (b == 0) return 0;
    return @divTrunc(a, b);
}

fn truncRatioSafe(a: i32, b: i32) i32 {
    if (b == 0 or b == -1) return 0;
    return @divTrunc(a, b);
}

/// `@rem` and `@mod` of the minimum by -1 stop a debug build on x86-64, as
/// the division would.
fn signedRemainders(a: i32, b: i32) i32 {
    // expect: 130:12: error: cannot prove a != -2147483648 or b != -1 (i32 overflow)
    if (b == 0) return 0;
    return @rem(a, b) +% @mod(a, b);
}

fn signedRemaindersSafe(a: i32, b: i32) i32 {
    if (b == 0 or b == -1) return 0;
    return @rem(a, b) +% @mod(a, b);
}

/// `@mod` by a positive literal is never negative, and less than it.
fn clockHour(x: i32) u8 {
    return @intCast(@mod(x, 12));
}

/// `@rem` takes the sign of `x`.
fn signedHour(x: i32) u8 {
    // expect: 147:12: error: cannot prove @rem(x, 12) <= 255 (u8 cast)
    // expect: 147:12: error: cannot prove @rem(x, 12) >= 0 (u8 cast)
    return @intCast(@rem(x, 12));
}

fn unsignedBuiltins(a: u32, d: u32) u32 {
    if (d == 0) return 0;
    return @divTrunc(a, d) +% @divFloor(a, d) +% @rem(a, d) +% @mod(a, d);
}

fn narrow(x: usize) u8 {
    // expect: 157:12: error: cannot prove x <= 255 (u8 cast)
    return @intCast(x);
}

fn narrowSmall(x: usize) u8 {
    if (x > 255) return 0;
    return @intCast(x);
}

fn toUnsigned(x: i8) u8 {
    // expect: 167:12: error: cannot prove x >= 0 (u8 cast)
    return @intCast(x);
}

/// A `u3` amount is less than 8, the width of `u8`.
fn shiftLeft(a: u8, b: u3) u8 {
    return (a << b) +% (a >> b);
}

fn half(a: u8) u8 {
    return (a >> 1) +% (a << 1);
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(2, average(1, 3));
    try std.testing.expectEqual(2, averageSmall(1, 3));
    try std.testing.expectEqual(2, difference(3, 1));
    try std.testing.expectEqual(2, distance(1, 3));
    try std.testing.expectEqual(6, product(2, 3));
    try std.testing.expectEqual(4, double(2));
    try std.testing.expectEqual(-3, opposite(3));
    try std.testing.expectEqual(0, oppositeOrZero(-128));
    try std.testing.expectEqual(1, takeAway(3, 2));
    try std.testing.expectEqual(0, takeAwaySome(2, 3));
    try std.testing.expectEqual(5, mix(1, 1));
    try std.testing.expectEqual(0, successor(255));
    try std.testing.expectEqual(0x34, low(0x1234));
    try std.testing.expectEqual(3, ratio(7, 2));
    try std.testing.expectEqual(0, ratioOrZero(7, 0));
    try std.testing.expectEqual(1, remainder(7, 2));
    try std.testing.expectEqual(7, lastDigit(1237));
    try std.testing.expectEqual(-4, floorRatio(-7, 2));
    try std.testing.expectEqual(-3, truncRatio(-7, 2));
    try std.testing.expectEqual(0, truncRatioSafe(-2147483648, -1));
    try std.testing.expectEqual(0, signedRemainders(7, -1));
    try std.testing.expectEqual(0, signedRemaindersSafe(-2147483648, -1));
    try std.testing.expectEqual(11, clockHour(-1));
    try std.testing.expectEqual(1, signedHour(13));
    try std.testing.expectEqual(8, unsignedBuiltins(7, 2));
    try std.testing.expectEqual(7, narrow(7));
    try std.testing.expectEqual(0, narrowSmall(300));
    try std.testing.expectEqual(7, toUnsigned(7));
    try std.testing.expectEqual(2, shiftLeft(1, 1));
    try std.testing.expectEqual(5, half(2));
}

/// By a negative literal, zct knows only that `@mod` fits its type.
fn negativeHour(x: i32) i32 {
    // expect: 216:5: error: cannot prove h <= 0 (assert)
    const h = @mod(x, -12);
    std.debug.assert(h <= 0);
    return h;
}

test negativeHour {
    try std.testing.expectEqual(-11, negativeHour(1));
}
