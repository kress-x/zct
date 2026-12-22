//! The fix for `total.zig`: at most 257 scores fit in a `u16` total, and
//! the invariant tells zct that after `n` scores the sum is at most
//! `n * 255`, so each step fits.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The sum of `scores`.
fn total(scores: []const u8) u16 {
    assert(scores.len <= 257);
    var sum: u16 = 0;
    //@ invariant |n| sum <= n * 255
    for (scores) |s| {
        sum += s;
    }
    return sum;
}

test "total of a few scores and of the most that fit" {
    try std.testing.expectEqual(@as(u16, 600), total(&.{ 100, 250, 250 }));
    const full: [257]u8 = @splat(255);
    try std.testing.expectEqual(@as(u16, 65535), total(&full));
}
