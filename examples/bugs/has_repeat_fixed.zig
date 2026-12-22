//! The fix for `has_repeat.zig`: the loop stops one byte earlier, and an
//! empty slice returns first, since `xs.len - 1` would wrap.
//@ check
const std = @import("std");

/// Whether two neighbors in `xs` are equal.
fn hasRepeat(xs: []const u8) bool {
    if (xs.len == 0) return false;
    for (0..xs.len - 1) |i| {
        if (xs[i] == xs[i + 1]) return true;
    }
    return false;
}

test "repeat at the start, at the end and nowhere" {
    try std.testing.expect(hasRepeat(&.{ 4, 4, 5 }));
    try std.testing.expect(hasRepeat(&.{ 3, 4, 4 }));
    try std.testing.expect(!hasRepeat(&.{ 4, 5 }));
    try std.testing.expect(!hasRepeat(&.{4}));
    try std.testing.expect(!hasRepeat(&.{}));
}
