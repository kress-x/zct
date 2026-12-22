//! The fix for `value.zig`: a line without `=` has an empty value.
//@ check
const std = @import("std");

/// The text after the first `=` of a `key=value` line, or nothing if the
/// line has no `=`.
fn value(line: []const u8) []const u8 {
    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return line[0..0];
    return line[eq + 1 ..];
}

test "value of a line with a value and of one without" {
    try std.testing.expectEqualSlices(u8, "1", value("a=1"));
    try std.testing.expectEqual(@as(usize, 0), value("a").len);
}
