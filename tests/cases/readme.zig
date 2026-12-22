const std = @import("std");
const assert = std.debug.assert;

//@ check
//@ ensures |r| lo <= r and r <= hi
fn middle(lo: usize, hi: usize) usize {
    assert(lo <= hi);
    return lo + (hi - lo) / 2;
}

//@ check
fn pivot(xs: []const u8) u8 {
    assert(xs.len > 0);
    return xs[middle(0, xs.len - 1)];
}

//@ check
fn pivotOf(line: []const u8) u8 {
    // expect: 23:12: error: cannot prove line.len > 0 (precondition)
    // expect: 23:12: note: known facts: line.len >= 0, line.len <= 18446744073709551615
    // expect: 23:12: note: the facts allow line.len = 0
    // expect: 13:5: note: precondition of 'pivot' declared here
    return pivot(line);
}

test "pivot" {
    try std.testing.expectEqual(4, pivotOf(&.{ 3, 1, 4, 1, 5 }));
}
