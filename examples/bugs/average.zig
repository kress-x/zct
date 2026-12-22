//! Bug: the sum of two `u32` values can overflow before it is halved, so
//! `average(4294967295, 1)` traps in safe builds and wraps in fast ones.
//! `average_fixed.zig` is the fix.
//@ check
const std = @import("std");

fn average(a: u32, b: u32) u32 {
    // expect: 9:15: error: cannot prove a + b <= 4294967295 (u32 overflow)
    return (a + b) / 2;
}

test "average of small values" {
    try std.testing.expectEqual(@as(u32, 2), average(1, 3));
}
