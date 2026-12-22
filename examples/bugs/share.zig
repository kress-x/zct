//! Bug: splitting a total between no people divides by zero, which traps.
//! `share_fixed.zig` is the fix.
//@ check
const std = @import("std");

fn share(total: u32, people: u32) u32 {
    // expect: 8:18: error: cannot prove people != 0 (division by zero)
    return total / people;
}

test "share between two people" {
    try std.testing.expectEqual(@as(u32, 5), share(10, 2));
}
