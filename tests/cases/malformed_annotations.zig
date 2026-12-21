//! Text that does not parse is an error where it fails to parse.
// expect: 3:11: error: 'check' takes nothing after it
//@ check the whole file
const std = @import("std");
const assert = std.debug.assert;

// expect: 8:21: error: expected expression, found 'EOF'
//@ ensures |r| r <=
fn one() u8 {
    return 1;
}

// expect: 14:5: error: 'ensures' needs an expression
//@ ensures
fn two() u8 {
    return 2;
}

// expect: 20:16: error: expected '|' after the captured name
//@ ensures |r r == 3
fn three() u8 {
    return 3;
}

// expect: 26:14: error: expected a name after '|'
//@ ensures |4| true
fn four() u8 {
    return 4;
}

fn five(xs: []const u8) usize {
    var i: usize = 0;
    // expect: 34:19: error: 'decreases' takes no capture
    //@ decreases |n| xs.len - i
    while (i < xs.len) : (i += 1) {}
    // expect: 37:28: error: expected ';' after statement
    //@ assert(i == xs.len)
    return i;
}

fn six(x: u8) u8 {
    //@ if (x < 6) {
    //@     assert(x < 7);
    // expect: 43:27: error: expected statement, found 'EOF'
    return x;
}

test "malformed annotations change nothing Zig builds" {
    try std.testing.expectEqual(1, one());
    try std.testing.expectEqual(2, two());
    try std.testing.expectEqual(3, three());
    try std.testing.expectEqual(4, four());
    try std.testing.expectEqual(5, five("abcde"));
    try std.testing.expectEqual(6, six(6));
}
