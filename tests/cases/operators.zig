//@ check
//! Operators and built-ins whose result zct knows only bounds of: the
//! saturating and bitwise operators, `@clz` and its like, and `@divExact`.
const std = @import("std");
const assert = std.debug.assert;

/// `a -| b` is at most `a`, and at least `a - b`.
fn saturated(xs: []const u8, by: usize) u8 {
    if (xs.len == 0) return 0;
    const i = xs.len -| by;
    if (by > 0) return xs[i];
    assert(i == xs.len);
    return 0;
}

/// `a +| b` is at least each of them, and at most their sum.
fn added(a: u8, b: u8) u8 {
    const sum = a +| b;
    assert(sum >= a and sum >= b);
    if (a < 5 and b < 5) return sum + 200;
    return 0;
}

/// It may be less than the sum.
fn addedAll(a: u8, b: u8) void {
    // expect: 28:5: error: cannot prove sum == @as(u32, a) + b (assert)
    const sum: u32 = a +| b;
    assert(sum == @as(u32, a) + b);
}

/// `a & b` is at most each of them.
fn masked(table: *const [16]u8, x: u32) u8 {
    return table[x & 0x0f];
}

fn maskedShort(table: *const [15]u8, x: u32) u8 {
    // expect: 38:17: error: cannot prove x & 0x0f < 15 (index out of bounds)
    return table[x & 0x0f];
}

/// `a | b` is at least each of them, `a | b` and `a ^ b` at most the sum.
fn joined(a: u8, b: u8) u8 {
    assert(a < 100 and b < 100);
    const either = a | b;
    assert(either >= a and either >= b);
    return either + (a ^ b) / 4;
}

/// `a ^ b` may be less than either.
fn exclusive(a: u8, b: u8) void {
    // expect: 53:5: error: cannot prove x >= a (assert)
    const x = a ^ b;
    assert(x >= a);
}

/// Of signed integers, only the type's range is known.
fn maskedSigned(a: i8) void {
    // expect: 60:5: error: cannot prove x <= 7 (assert)
    const x = a & 7;
    assert(x <= 7);
}

fn complement(a: u8) u8 {
    return ~a / 2 + 1;
}

fn complementMore(a: u8) u8 {
    // expect: 69:15: error: cannot prove ~a + 1 <= 255 (u8 overflow)
    return ~a + 1;
}

/// The bits counted are at most the width.
fn log2(x: u64) u32 {
    assert(x > 0);
    const zeros: u32 = @clz(x);
    return 64 - zeros;
}

fn log2Less(x: u64) u32 {
    // expect: 82:15: error: cannot prove 63 - zeros >= 0 (u32 overflow)
    const zeros: u32 = @clz(x);
    return 63 - zeros;
}

/// Zig gives the absolute value of an `i8` as a `u8`: that of -128 fits.
fn distance(a: i8) u8 {
    const d = @abs(a);
    assert(d >= a);
    return d;
}

fn distanceLess(a: i8) void {
    // expect: 95:5: error: cannot prove d <= 127 (assert)
    const d = @abs(a);
    assert(d <= 127);
}

fn quarter(n: u32) u32 {
    if (n % 4 != 0) return 0;
    return @divExact(n, 4);
}

fn quarterOf(n: u32) u32 {
    // expect: 105:12: error: cannot prove n % 4 == 0 (inexact division)
    return @divExact(n, 4);
}

fn exactBy(n: u32, d: u32) u32 {
    // expect: 111:12: error: cannot prove d != 0 (division by zero)
    // expect: 111:12: error: cannot prove n % d == 0 (inexact division)
    return @divExact(n, d);
}

fn flag(on: bool) u8 {
    return 254 + @as(u8, @intFromBool(on));
}

/// `a ++ b` is as long as both.
fn greeting() u8 {
    const text = "hello, " ++ "world";
    return text[11];
}

fn greetingLonger() u8 {
    // expect: 127:16: error: cannot prove 12 < text.len (index out of bounds)
    const text = "hello, " ++ "world";
    return text[12];
}

/// A `@panic` claims that no path reaches it.
fn known(x: u8) u8 {
    // expect: 133:16: error: cannot prove this path is impossible (unreachable)
    if (x > 9) @panic("too large");
    return x;
}

fn small(x: u8) u8 {
    const digit = x % 10;
    if (digit > 9) @panic("too large");
    return digit;
}

/// `@memset` writes the items: what was known of them is gone.
fn cleared(xs: []u8) u8 {
    // expect: 149:5: error: cannot prove xs[0] == 1 (assert)
    if (xs.len == 0) return 0;
    xs[0] = 1;
    @memset(xs, 0);
    assert(xs[0] == 1);
    return xs[xs.len - 1];
}

const Color = enum(u8) { red, green };

fn name(c: Color) []const u8 {
    const code: u8 = @backingInt(c);
    if (code > 1) return "none";
    return @tagName(c);
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(3, saturated(&.{ 1, 2, 3 }, 1));
    try expectEqual(203, added(1, 2));
    addedAll(1, 2);
    try expectEqual(0, masked(&@splat(0), 77));
    try expectEqual(0, maskedShort(&@splat(0), 1));
    try expectEqual(3, joined(1, 2));
    exclusive(1, 2);
    maskedSigned(9);
    try expectEqual(128, complement(0));
    try expectEqual(255, complementMore(1));
    try expectEqual(1, log2(1));
    try expectEqual(0, log2Less(1));
    try expectEqual(128, distance(-128));
    distanceLess(-1);
    try expectEqual(2, quarter(8));
    try expectEqual(2, quarterOf(8));
    try expectEqual(2, exactBy(8, 4));
    try expectEqual(255, flag(true));
    try expectEqual('d', greeting());
    _ = &greetingLonger;
    try expectEqual(1, known(1));
    try expectEqual(1, small(11));
    _ = &cleared;
    try std.testing.expectEqualStrings("red", name(.red));
}

/// An `if` in an operand of `and` is a value.
fn within(a: u8, b: bool) u8 {
    const ok = a < 100 and (if (b) a > 3 else a > 5);
    if (ok) return a + 100;
    return 0;
}

fn withinWrong(a: u8, b: bool) u8 {
    // expect: 199:22: error: cannot prove a + 100 <= 255 (u8 overflow)
    const ok = a < 200 and (if (b) a > 3 else a > 5);
    if (ok) return a + 100;
    return 0;
}

test within {
    try std.testing.expectEqual(104, within(4, true));
    try std.testing.expectEqual(0, withinWrong(4, false));
}
