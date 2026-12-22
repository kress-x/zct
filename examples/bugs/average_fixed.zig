//! The fix for `average.zig`: the sum is taken in `u64`, where it fits,
//! and half of it fits back in `u32`.
//@ check
const std = @import("std");

fn average(a: u32, b: u32) u32 {
    const wide: u64 = a;
    return @intCast((wide + b) / 2);
}

test "average of small values and of the largest ones" {
    try std.testing.expectEqual(@as(u32, 2), average(1, 3));
    try std.testing.expectEqual(@as(u32, 4294967295), average(4294967295, 4294967295));
}
