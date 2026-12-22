//! The obligations of indexing, slicing and `@memcpy`: an index must be
//! less than the length, a slice must start at or before its end and end
//! at or before the length, and `@memcpy` must copy between slices of the
//! same length. Provisional name.
//@ check
const std = @import("std");

fn first(xs: []const u8) u8 {
    // expect: 10:14: error: cannot prove 0 < xs.len (index out of bounds)
    return xs[0];
}

/// The branch condition is a fact, so the index is in bounds.
fn at(xs: []const u8, i: usize) u8 {
    if (i < xs.len) return xs[i];
    return 0;
}

fn atOrEnd(xs: []const u8, i: usize) u8 {
    // expect: 21:31: error: cannot prove i < xs.len (index out of bounds)
    if (i <= xs.len) return xs[i];
    return 0;
}

/// An array's length is part of its type.
fn digit(digits: [10]u8, d: u8) u8 {
    // expect: 29:18: error: cannot prove d < 10 (index out of bounds)
    if (d < 10) return digits[d];
    return digits[d];
}

fn put(xs: []u8, i: usize, x: u8) void {
    // expect: 35:7: error: cannot prove i < xs.len (index out of bounds)
    if (i < xs.len) xs[i] = x;
    xs[i] = x;
}

fn middle(xs: []const u8, a: usize, b: usize) []const u8 {
    // expect: 42:14: error: cannot prove a <= b (slice start after end)
    // expect: 42:14: error: cannot prove b <= xs.len (index out of bounds)
    if (a <= b and b <= xs.len) return xs[a..b];
    return xs[a..b];
}

fn prefix(xs: []const u8, n: usize) []const u8 {
    // expect: 47:14: error: cannot prove n <= xs.len (index out of bounds)
    return xs[0..n];
}

fn rest(xs: []const u8) []const u8 {
    // expect: 52:14: error: cannot prove 1 <= xs.len (index out of bounds)
    return xs[1..];
}

fn restOrEmpty(xs: []const u8) []const u8 {
    if (xs.len == 0) return xs;
    return xs[1..];
}

/// A slice's length is its end less its start.
fn second(xs: []const u8) u8 {
    if (xs.len < 3) return 0;
    const ys = xs[1..3];
    return ys[1];
}

fn copy(dst: []u8, src: []const u8) void {
    // expect: 69:5: error: cannot prove dst.len == src.len (@memcpy lengths)
    @memcpy(dst, src);
}

fn copyPrefix(dst: []u8, src: []const u8) void {
    if (src.len > dst.len) return;
    @memcpy(dst[0..src.len], src);
}

test "the checked functions run as plain Zig" {
    const xs = [_]u8{ 1, 2, 3, 4 };
    try std.testing.expectEqual(1, first(&xs));
    try std.testing.expectEqual(2, at(&xs, 1));
    try std.testing.expectEqual(0, at(&xs, 4));
    try std.testing.expectEqual(3, atOrEnd(&xs, 2));
    try std.testing.expectEqual(9, digit(.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 }, 9));
    var ys = [_]u8{ 0, 0 };
    put(&ys, 1, 5);
    try std.testing.expectEqual(5, ys[1]);
    try std.testing.expectEqualSlices(u8, &.{ 2, 3 }, middle(&xs, 1, 3));
    try std.testing.expectEqualSlices(u8, &.{ 1, 2 }, prefix(&xs, 2));
    try std.testing.expectEqualSlices(u8, &.{ 2, 3, 4 }, rest(&xs));
    try std.testing.expectEqualSlices(u8, &.{}, restOrEmpty(&.{}));
    try std.testing.expectEqual(3, second(&xs));
    copy(&ys, xs[0..2]);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2 }, &ys);
    copyPrefix(&ys, xs[2..3]);
    try std.testing.expectEqualSlices(u8, &.{ 3, 2 }, &ys);
}

/// An index, a slice or a `.?` that zct cannot prove is one error: the code
/// after it relies on it, since the program would have stopped there.
fn repeated(xs: []const u8, i: usize, x: ?u8) u8 {
    // expect: 104:19: error: cannot prove i < xs.len (index out of bounds)
    // expect: 106:25: error: cannot prove 2 <= xs[1..].len (index out of bounds)
    // expect: 107:51: error: cannot prove x != null (null unwrap)
    const one = xs[i];
    const tail = xs[i..];
    const more = xs[1..][0..2];
    return one +% tail[0] +% more[1] +% xs[2] +% x.? +% x.?;
}

/// Another index is another claim.
fn repeatedWrong(xs: []const u8, i: usize) u8 {
    // expect: 114:14: error: cannot prove i < xs.len (index out of bounds)
    // expect: 114:23: error: cannot prove i + 1 < xs.len (index out of bounds)
    return xs[i] +% xs[i + 1];
}
