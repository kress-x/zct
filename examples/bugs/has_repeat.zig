//! Bug: the loop compares each byte with the next one, and the last byte
//! has no next one: `hasRepeat(&.{4})` reads past the end, which traps.
//! `has_repeat_fixed.zig` is the fix.
//@ check
const std = @import("std");

/// Whether two neighbors in `xs` are equal.
fn hasRepeat(xs: []const u8) bool {
    for (0..xs.len) |i| {
        // expect: 11:24: error: cannot prove i + 1 < xs.len (index out of bounds)
        if (xs[i] == xs[i + 1]) return true;
    }
    return false;
}

test "repeat at the start" {
    try std.testing.expect(hasRepeat(&.{ 4, 4, 5 }));
}
