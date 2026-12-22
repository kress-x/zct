//! How zct sees Zig's types: an integer type is the integers in its range,
//! with `usize` and `isize` as 64-bit; a slice has a `usize` length; an
//! array's length is known; and `f32` and `f64` are opaque.
//@ check
const std = @import("std");

/// Two lengths can add up past the largest `usize`.
fn total(a: usize, b: usize) usize {
    // expect: 10:14: error: cannot prove a + b <= 18446744073709551615 (usize overflow)
    return a + b;
}

fn offset(a: isize, b: isize) isize {
    // expect: 16:14: error: cannot prove a + b <= 9223372036854775807 (isize overflow)
    // expect: 16:14: error: cannot prove a + b >= -9223372036854775808 (isize overflow)
    return a + b;
}

/// A slice's length is a `usize`, so one past it can overflow.
fn pastEnd(xs: []const u8) usize {
    // expect: 22:19: error: cannot prove xs.len + 1 <= 18446744073709551615 (usize overflow)
    return xs.len + 1;
}

fn middle(xs: []const u8) usize {
    return xs.len / 2;
}

/// An array's length is known, so the sum is too.
fn cells(row: [3]u8, column: [4]u8) usize {
    return row.len + column.len;
}

/// The length is a `usize` all the same, so the sum is one too, and
/// cannot overflow.
fn padded(row: [3]u8, extra: u8) usize {
    return row.len + extra;
}

/// Zig knows the length at compile time, so it fits a `u8`.
fn width(row: [3]u8) u8 {
    return row.len;
}

fn view(xs: []u8) []const u8 {
    return xs;
}

fn yes() bool {
    return true;
}

fn same(flag: bool) bool {
    return flag;
}

/// Float operations have no obligations: division by zero gives an
/// infinity or NaN in Zig's default float mode.
fn ratio(a: f64, b: f64) f64 {
    return a / b;
}

fn sum32(a: f32, b: f32) f32 {
    return a + b;
}

/// A many-item pointer is opaque: zct cannot tell how many items it has.
fn first(p: [*]const u8) u8 {
    // expect: 70:13: error: unsupported construct: indexing
    return p[0];
}

test "the checked functions run as plain Zig" {
    var buffer = [_]u8{ 1, 2, 3 };
    const row = [3]u8{ 1, 2, 3 };
    const column = [4]u8{ 1, 2, 3, 4 };
    try std.testing.expectEqual(3, total(1, 2));
    try std.testing.expectEqual(-1, offset(1, -2));
    try std.testing.expectEqual(4, pastEnd(&buffer));
    try std.testing.expectEqual(1, middle(&buffer));
    try std.testing.expectEqual(7, cells(row, column));
    try std.testing.expectEqual(258, padded(row, 255));
    try std.testing.expectEqual(3, width(row));
    try std.testing.expectEqualSlices(u8, &buffer, view(&buffer));
    try std.testing.expect(yes());
    try std.testing.expect(!same(false));
    try std.testing.expectEqual(0.5, ratio(1, 2));
    try std.testing.expectEqual(3, sum32(1, 2));
    try std.testing.expectEqual(1, first(&buffer));
}
