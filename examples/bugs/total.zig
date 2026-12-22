//! Bug: the total of many scores passes the `u16` range, which traps: 258
//! scores of 255 add up to 65790. `total_fixed.zig` is the fix.
//@ check
const std = @import("std");

/// The sum of `scores`.
fn total(scores: []const u8) u16 {
    var sum: u16 = 0;
    for (scores) |s| {
        // expect: 11:13: error: cannot prove sum + s <= 65535 (u16 overflow)
        sum += s;
    }
    return sum;
}

test "total of a few scores" {
    try std.testing.expectEqual(@as(u16, 600), total(&.{ 100, 250, 250 }));
}
