//! Without a `check` at the top, only annotated functions are checked.
const std = @import("std");

// expect: 6:5: error: unsupported construct: 'ensures'
// expect: 8:14: error: cannot prove a + b <= 255 (u8 overflow)
//@ ensures |r| r >= a
fn sum(a: u8, b: u8) u8 {
    return a + b;
}

/// The same bug, unannotated, so not checked.
fn sameSum(a: u8, b: u8) u8 {
    return a + b;
}

//@ check
fn ratio(a: u32, d: u32) u32 {
    // expect: 19:14: error: cannot prove d != 0 (division by zero)
    return a / d;
}

test "the functions run as plain Zig" {
    try std.testing.expectEqual(3, sum(1, 2));
    try std.testing.expectEqual(3, sameSum(1, 2));
    try std.testing.expectEqual(2, ratio(4, 2));
}
