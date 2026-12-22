//! Prints the middle index of a range. zct checks `middle`: the sum
//! `lo + hi` could overflow, so it takes half of the distance instead.
const std = @import("std");
const assert = std.debug.assert;

//@ check
//@ ensures |r| lo <= r and r <= hi
fn middle(lo: usize, hi: usize) usize {
    assert(lo <= hi);
    return lo + (hi - lo) / 2;
}

pub fn main() void {
    std.debug.print("{d}\n", .{middle(3, 10)});
}

test "middle of a range and of the largest one" {
    try std.testing.expectEqual(@as(usize, 6), middle(3, 10));
    try std.testing.expectEqual(@as(usize, std.math.maxInt(usize) - 1), middle(std.math.maxInt(usize) - 2, std.math.maxInt(usize)));
}
