//! Bug: a line without `=` has no value, `indexOfScalar` returns null, and
//! `.?` on null traps. `value_fixed.zig` is the fix.
//@ check
const std = @import("std");

/// The text after the first `=` of a `key=value` line.
fn value(line: []const u8) []const u8 {
    const eq = std.mem.indexOfScalar(u8, line, '=');
    // expect: 10:19: error: cannot prove eq != null (null unwrap)
    return line[eq.? + 1 ..];
}

test "value of a line with a key and a value" {
    try std.testing.expectEqualSlices(u8, "1", value("a=1"));
}
