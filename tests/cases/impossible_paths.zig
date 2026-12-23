//! zct reports nothing where no run gets because the tests before it
//! contradict each other, though they say nothing about the claim itself.
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn contradictingTests(a: usize, b: u8) u8 {
    if (a > 3) if (a < 2) return b + 1;
    return b;
}

/// 4 passes both tests.
fn testsThatAgree(a: usize, b: u8) u8 {
    // expect: 15:36: error: cannot prove b + 1 <= 255 (u8 overflow)
    if (a > 3) if (a < 5) return b + 1;
    return b;
}

fn noOtherValue(a: usize, b: u8) u8 {
    if (a < 4) switch (a) {
        0...3 => return b,
        else => return b + 1,
    };
    return b;
}

fn oneOtherValue(a: usize, b: u8) u8 {
    // expect: 31:26: error: cannot prove b + 1 <= 255 (u8 overflow)
    if (a < 5) switch (a) {
        0...3 => return b,
        else => return b + 1,
    };
    return b;
}

/// The code after an `assert` runs only if it held, so the overflow is
/// impossible, and the `assert` itself is the error.
fn afterFailedAssert(a: usize, b: u8) u8 {
    // expect: 41:9: error: cannot prove a > 3 (assert)
    if (a < 2) {
        assert(a > 3);
        return b + 1;
    }
    return b;
}

/// An index that is out of bounds is one error, and says nothing about the
/// overflow after it.
fn afterFailedIndex(xs: []const u8, i: usize, b: u8) u8 {
    // expect: 53:21: error: cannot prove i < xs.len (index out of bounds)
    // expect: 54:24: error: cannot prove b + 1 <= 255 (u8 overflow)
    if (i >= xs.len) {
        const x = xs[i];
        return x +% (b + 1);
    }
    return b;
}

/// So is an overflow.
fn afterOverflow(a: u8, b: u8) u8 {
    // expect: 64:21: error: cannot prove a + 10 <= 255 (u8 overflow)
    // expect: 65:24: error: cannot prove b + 1 <= 255 (u8 overflow)
    if (a > 250) {
        const x = a + 10;
        return x -% (b + 1);
    }
    return b;
}

/// The facts of two paths do not mix.
fn otherPath(a: usize, b: u8) u8 {
    // expect: 77:14: error: cannot prove c + 1 <= 255 (u8 overflow)
    var c = b;
    if (a > 3) {
        if (a < 2) c = b + 1;
    }
    return c + 1;
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(1, contradictingTests(4, 1));
    try expectEqual(2, testsThatAgree(4, 1));
    try expectEqual(1, noOtherValue(3, 1));
    try expectEqual(2, oneOtherValue(4, 1));
    try expectEqual(1, afterFailedAssert(4, 1));
    try expectEqual(1, afterFailedIndex("ab", 0, 1));
    try expectEqual(1, afterOverflow(1, 1));
    try expectEqual(2, otherPath(4, 1));
}
