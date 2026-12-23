//! Bug: the slice points into `buf`, which ends when the function returns.
//! Zig itself rejects `return &buf`, but not the same through a variable.
//! `digits_fixed.zig` is the fix.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The two decimal digits of a minute or a second.
fn twoDigits(n: u8) []const u8 {
    // expect: 17:5: error: the returned value points into 'buf', which ends when 'twoDigits' returns
    // expect: 16:32: note: borrowed here
    assert(n < 100);
    var buf: [2]u8 = undefined;
    buf[0] = '0' + n / 10;
    buf[1] = '0' + n % 10;
    const digits: []const u8 = &buf;
    return digits;
}

test "the length of two digits" {
    try std.testing.expectEqual(@as(usize, 2), twoDigits(7).len);
}
