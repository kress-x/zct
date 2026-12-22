//! Functions with so many paths that zct merges them: what a value is on
//! each path is then lost after it, but no claim about it is.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// Of the value of an `if`, only its type is known.
fn valueWrong(a: u8) u8 {
    // expect: 24:5: error: cannot prove k <= 2 (assert)
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    const k: u8 = if (n > 3) 1 else 2;
    assert(k <= 2);
    return k;
}

//@ ensures |_| n <= 9
fn fits(n: u8) error{Big}!u8 {
    if (n > 9) return error.Big;
    return n / 2;
}

/// The call in the test is the same on both paths, so what it promises
/// holds after them.
fn tested(a: u8, b: u8) error{Big}!u8 {
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    if (try fits(b) == 0) n +%= 1;
    assert(b <= 9);
    return n;
}

/// A postcondition speaks of the values that are not `null`, so the paths
/// that give one return apart.
//@ ensures |r| r < 10
fn found(a: u8, b: u8) ?u8 {
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    return if (n > 3) (if (b >= 10) null else b) else null;
}

//@ ensures |r| r < 10
fn foundWrong(a: u8, b: u8) ?u8 {
    // expect: 91:5: error: cannot prove (if (n > 3) (if (b > 10) null else b) else null).? < 10 (postcondition)
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    return if (n > 3) (if (b > 10) null else b) else null;
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(2, valueWrong(1));
    try std.testing.expectEqual(3, try tested(3, 4));
    try std.testing.expectEqual(5, found(4, 5));
    try std.testing.expectEqual(null, foundWrong(4, 11));
}
