//! The fix for `digits.zig`: the caller gives the memory for the digits.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The two decimal digits of a minute or a second, written to `buf`.
fn twoDigits(buf: *[2]u8, n: u8) []const u8 {
    assert(n < 100);
    buf[0] = '0' + n / 10;
    buf[1] = '0' + n % 10;
    return buf;
}

test "two digits" {
    var buf: [2]u8 = undefined;
    try std.testing.expectEqualStrings("07", twoDigits(&buf, 7));
}
