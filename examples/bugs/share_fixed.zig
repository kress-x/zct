//! The fix for `share.zig`: with no people, nobody gets a share.
//@ check
const std = @import("std");

fn share(total: u32, people: u32) u32 {
    if (people == 0) return 0;
    return total / people;
}

test "share between two people and between none" {
    try std.testing.expectEqual(@as(u32, 5), share(10, 2));
    try std.testing.expectEqual(@as(u32, 0), share(10, 0));
}
