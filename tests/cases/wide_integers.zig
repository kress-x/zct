//! Integer types of up to 128 bits have exact ranges, as the narrower ones
//! do, and literals of more than 64 bits are integers too.
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn sum(a: u128, b: u128) u128 {
    // expect: 12:14: error: cannot prove a + b <= 340282366920938463463374607431768211455 (u128 overflow)
    // expect: 12:14: note: known facts: a >= 0, a <= 340282366920938463463374607431768211455, b >= 0, b <= 340282366920938463463374607431768211455
    // expect: 12:14: note: the facts allow a = 340282366920938463463374607431768211455, b = 1
    // expect: 12:14: note: to fix: assert a bound at the start of the function, or use '+%'
    return a + b;
}

fn negated(a: i128) i128 {
    // expect: 20:12: error: cannot prove -a <= 170141183460469231731687303715884105727 (i128 overflow)
    // expect: 20:12: note: known facts: a >= -170141183460469231731687303715884105728, a <= 170141183460469231731687303715884105727
    // expect: 20:12: note: the facts allow a = -170141183460469231731687303715884105728
    // expect: 20:12: note: to fix: assert a bound at the start of the function, or use '-%'
    return -a;
}

/// 65 bits are enough for the sum of two `u64`, ...
fn carried(a: u64, b: u64) u65 {
    const wide: u65 = a;
    return wide + b;
}

/// ... but not of three.
fn carriedTwice(a: u64, b: u64, c: u64) u65 {
    // expect: 36:21: error: cannot prove wide + b + c <= 36893488147419103231 (u65 overflow)
    // expect: 36:21: note: known facts: a >= 0, a <= 18446744073709551615, b >= 0, b <= 18446744073709551615, c >= 0, c <= 18446744073709551615, a + b <= 36893488147419103231
    // expect: 36:21: note: the facts allow a = 18446744073709551615, b = 2, c = 18446744073709551615
    // expect: 36:21: note: to fix: assert a bound at the start of the function, or use '+%'
    const wide: u65 = a;
    return wide + b + c;
}

/// The product of two `u64` fits 128 bits, though zct cannot tell: it does
/// not multiply bounds.
fn product(a: u64, b: u64) u128 {
    // expect: 46:17: error: cannot prove wide * b <= 340282366920938463463374607431768211455 (u128 overflow)
    // expect: 46:17: note: known facts: a >= 0, a <= 18446744073709551615, b >= 0, b <= 18446744073709551615
    // expect: 46:17: note: to fix: assert a bound at the start of the function, or use '*%'
    const wide: u128 = a;
    return wide * b;
}

fn halves(x: u128) u64 {
    const high: u64 = @intCast(x >> 64);
    const low: u64 = @truncate(x);
    return high +% low;
}

/// 63 bits leave one too many.
fn shiftedShort(x: u128) u64 {
    // expect: 60:12: error: cannot prove x >> 63 <= 18446744073709551615 (u64 cast)
    // expect: 60:12: note: known facts: x >= 0, x <= 340282366920938463463374607431768211455, @divFloor(x, 9223372036854775808) * 9223372036854775808 <= x, x < @divFloor(x, 9223372036854775808) * 9223372036854775808 + 9223372036854775808
    // expect: 60:12: note: the facts allow @divFloor(x, 9223372036854775808) = 18446744073709551616, x = 170141183460469231731687303715884105728
    return @intCast(x >> 63);
}

/// The width of `u128` is 128.
fn shifted(x: u128, n: u8) u128 {
    // expect: 68:20: error: cannot prove n <= 127 (u7 cast)
    // expect: 68:20: note: known facts: n >= 0, n <= 255
    // expect: 68:20: note: the facts allow n = 128
    const by: u7 = @intCast(n);
    return x << by;
}

fn largest(x: u128) bool {
    assert(x <= 340282366920938463463374607431768211455);
    const top: u128 = 0xffff_ffff_ffff_ffff_ffff_ffff_ffff_ffff;
    return x == top;
}

fn tooLarge(x: i128) void {
    assert(x <= 170141183460469231731687303715884105726);
}

fn tooLargeFor(x: i128) i128 {
    // expect: 91:5: error: cannot prove x <= 170141183460469231731687303715884105726 (precondition)
    // expect: 91:5: note: known facts: x >= -170141183460469231731687303715884105728, x <= 170141183460469231731687303715884105727
    // expect: 91:5: note: the facts allow x = 170141183460469231731687303715884105727
    // expect: 79:5: note: precondition of 'tooLarge' declared here
    // expect: 92:14: error: cannot prove x + 1 <= 170141183460469231731687303715884105727 (i128 overflow)
    // expect: 92:14: note: known facts: x >= -170141183460469231731687303715884105728, x <= 170141183460469231731687303715884105727
    // expect: 92:14: note: the facts allow x = 170141183460469231731687303715884105727
    // expect: 92:14: note: to fix: assert a bound at the start of the function, or use '+%'
    tooLarge(x);
    return x + 1;
}

/// A cast to a type of the same width loses the sign.
fn unsigned(x: i128) u128 {
    // expect: 100:12: error: cannot prove x >= 0 (u128 cast)
    // expect: 100:12: note: known facts: x >= -170141183460469231731687303715884105728, x <= 170141183460469231731687303715884105727
    // expect: 100:12: note: the facts allow x = -1
    return @intCast(x);
}

fn wrapped(x: u128) u128 {
    const y = x +% 1;
    if (y == 0) assert(x == 340282366920938463463374607431768211455);
    return y;
}

/// zct reads no type wider than 128 bits, so it assumes that what this does
/// to such values does not trap.
fn wider(x: u129) u129 {
    // expect: 114:14: note: 'u129' is a type zct cannot read, so it assumes that operations on its values do not trap
    const y = x;
    return y + 1;
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    const top = std.math.maxInt(u128);
    try expectEqual(3, sum(1, 2));
    try expectEqual(-1, negated(1));
    try expectEqual(1 << 64, carried(std.math.maxInt(u64), 1));
    try expectEqual(6, carriedTwice(1, 2, 3));
    try expectEqual(6, product(2, 3));
    try expectEqual(3, halves((1 << 64) + 2));
    try expectEqual(2, shiftedShort(1 << 64));
    try expectEqual(4, shifted(1, 2));
    try expectEqual(true, largest(top));
    try expectEqual(1, tooLargeFor(0));
    try expectEqual(1, unsigned(1));
    try expectEqual(0, wrapped(top));
    try expectEqual(2, wider(1));
}
