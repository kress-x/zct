//! The obligations of paths: `unreachable` must stand on a path that the
//! facts rule out, and an assert's condition must hold where it stands,
//! after which it is a fact. Provisional name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// Each value below 3 has its own prong, so `else` cannot be reached.
fn letter(x: u8) u8 {
    if (x >= 3) return 0;
    return switch (x) {
        0 => 'a',
        1 => 'b',
        2 => 'c',
        else => unreachable,
    };
}

fn letterAny(x: u8) u8 {
    return switch (x) {
        0 => 'a',
        1 => 'b',
        // expect: 24:17: error: cannot prove this path is impossible (unreachable)
        else => unreachable,
    };
}

/// No `u8` is above 255.
fn small(x: u8) u8 {
    if (x > 255) unreachable;
    return x;
}

fn smaller(x: u8) u8 {
    // expect: 36:18: error: cannot prove this path is impossible (unreachable)
    if (x > 100) unreachable;
    return x;
}

/// The assert fails for `n < 2`, and after it the division is safe.
fn halve(n: u32) u32 {
    const x = n / 2;
    // expect: 44:5: error: cannot prove x > 0 (assert)
    assert(x > 0);
    return n / x;
}

fn halveOrZero(n: u32) u32 {
    const x = n / 2;
    if (x == 0) return 0;
    assert(x > 0);
    return n / x;
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual('b', letter(1));
    try std.testing.expectEqual(0, letter(3));
    try std.testing.expectEqual('a', letterAny(0));
    try std.testing.expectEqual(7, small(7));
    try std.testing.expectEqual(7, smaller(7));
    try std.testing.expectEqual(2, halve(4));
    try std.testing.expectEqual(0, halveOrZero(1));
}
