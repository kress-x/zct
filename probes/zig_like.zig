//@ check
const std = @import("std");
const assert = std.debug.assert;

/// Returns the byte at `i`.
//@ ensures |r| r == xs[i]
fn get(xs: []const u8, i: usize) u8 {
    assert(i < xs.len);
    return xs[i];
}

// zct: cannot prove a + b <= 4294967295 (u32 overflow).
fn average(a: u32, b: u32) u32 {
    return (a + b) / 2;
}

//@ ensures |r| r <= xs.len * 255
fn sum(xs: []const u8) u32 {
    assert(xs.len <= std.math.maxInt(u32) / 255);
    var total: u32 = 0;
    //@ invariant |n| total <= n * 255
    for (xs) |x| {
        total += x;
    }
    return total;
}

//@ ensures |n| n <= xs.len
//@ decreases xs.len
fn count(xs: []const u8, v: u8) usize {
    if (xs.len == 0) return 0;
    const rest = count(xs[1..], v);
    return if (xs[0] == v) rest + 1 else rest;
}

//@ law
fn getFirst(xs: []const u8) void {
    assert(xs.len > 0);
    assert(get(xs, 0) == xs[0]);
}

//@ law
//@ decreases xs.len
fn countTwo(xs: []const u8, v: u8, w: u8) void {
    assert(v != w);
    //@ if (xs.len > 0) countTwo(xs[1..], v, w);
    assert(count(xs, v) + count(xs, w) <= xs.len);
}

test "laws run as tests" {
    getFirst("abc");
    countTwo("abcab", 'a', 'b');
    try std.testing.expectEqual(@as(u32, 6), sum(&.{ 1, 2, 3 }));
    try std.testing.expectEqual(@as(u32, 2), average(1, 3));
}
