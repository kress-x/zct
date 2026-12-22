//! Prints the middle index of a range. zct checks `middle`: the sum
//! `lo + hi` could overflow, so it takes half of the distance instead.
//! `middleOfNext` is a law about it, which `laws.digest` keeps from being
//! weakened unnoticed.
const std = @import("std");
const assert = std.debug.assert;

//@ check
//@ ensures |r| lo <= r and r <= hi
pub fn middle(lo: usize, hi: usize) usize {
    assert(lo <= hi);
    return lo + (hi - lo) / 2;
}

/// The middle of two numbers in a row is the first of them.
//@ law
fn middleOfNext(lo: usize) void {
    assert(lo < std.math.maxInt(usize));
    assert(middle(lo, lo + 1) == lo);
}

pub fn main() void {
    std.debug.print("{d}\n", .{middle(3, 10)});
}

test "middle of a range and of the largest one" {
    try std.testing.expectEqual(@as(usize, 6), middle(3, 10));
    try std.testing.expectEqual(@as(usize, std.math.maxInt(usize) - 1), middle(std.math.maxInt(usize) - 2, std.math.maxInt(usize)));
}

test "the law holds on samples" {
    middleOfNext(0);
    middleOfNext(41);
}
