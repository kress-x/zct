//! A function without a body has nothing to check. Its promises count only
//! once `//@ trusted` says that a person checked them.
//@ check
const std = @import("std");

//@ trusted
//@ ensures |r| r >= 0
extern fn abs(x: c_int) c_int;

// expect: 11:5: error: 'ensures' before a function without a body needs '//@ trusted' too
//@ ensures |r| r >= 0
extern fn labs(x: i64) i64;

extern fn toupper(c: c_int) c_int;

fn size(x: c_int) c_uint {
    if (x == std.math.minInt(c_int)) return 0;
    return @intCast(abs(x));
}

/// zct takes no promise from `labs`.
fn sizeLong(x: i64) u64 {
    // expect: 25:12: error: cannot prove labs(x) >= 0 (u64 cast)
    if (x == std.math.minInt(i64)) return 0;
    return @intCast(labs(x));
}

fn upper(c: u8) u8 {
    const u = toupper(c);
    if (u < 0 or u > 255) return c;
    return @intCast(u);
}

fn upperWrong(c: u8) u8 {
    // expect: 37:12: error: cannot prove toupper(c) <= 255 (u8 cast)
    // expect: 37:12: error: cannot prove toupper(c) >= 0 (u8 cast)
    return @intCast(toupper(c));
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(3, size(-3));
    try std.testing.expectEqual(3, sizeLong(-3));
    try std.testing.expectEqual('A', upper('a'));
    try std.testing.expectEqual('A', upperWrong('a'));
}
