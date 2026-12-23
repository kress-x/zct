//! A local that a loop only adds to, or only takes from, stays on one side
//! of its value before the loop, with no invariant.
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn backward(xs: []const u8) u8 {
    var i = xs.len;
    var n: u8 = 0;
    while (i > 0) {
        i -= 1;
        n +%= xs[i];
    }
    return n;
}

/// It may be as large as before the loop.
fn backwardWrong(xs: []const u8) u8 {
    // expect: 22:38: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    var n: u8 = 0;
    while (i > 0) : (i -= 1) n +%= xs[i];
    return n;
}

fn upward(xs: []const u8, start: usize) usize {
    // expect: 29:26: error: cannot prove i + 2 <= 18446744073709551615 (usize overflow)
    var i = start;
    while (i < xs.len) i += 2;
    assert(i >= start);
    return i - start;
}

fn upwardWrong(xs: []const u8, start: usize) usize {
    // expect: 38:26: error: cannot prove i + 2 <= 18446744073709551615 (usize overflow)
    // expect: 39:5: error: cannot prove i > start (assert)
    var i = start;
    while (i < xs.len) i += 2;
    assert(i > start);
    return i;
}

/// An inner loop takes from the value the outer one left.
fn nested(xs: []const u8) usize {
    var end = xs.len;
    var steps: usize = 0;
    while (end > 0) {
        end -= 1;
        var i = end;
        while (i > 0) {
            i -|= 2;
            steps +%= xs[i];
        }
        steps +%= xs[end];
    }
    return steps;
}

/// One that also moves the other way has no bound.
fn bothWays(xs: []const u8, up: bool) u8 {
    // expect: 66:15: error: cannot prove i < xs.len (index out of bounds)
    // expect: 67:19: error: cannot prove i + 2 <= 18446744073709551615 (usize overflow)
    var i = xs.len;
    while (i > 0) {
        i -= 1;
        if (xs[i] == 0) return 1;
        if (up) i += 2;
    }
    return 0;
}

/// So has one that is set, or that code may write through a pointer.
fn set(xs: []const u8, k: usize) u8 {
    // expect: 78:15: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    while (i > 0) {
        i -= 1;
        if (xs[i] == 0) return 1;
        i = k;
    }
    return 0;
}

fn through(xs: []const u8, k: usize) u8 {
    // expect: 90:9: error: 'i' changes while 'p' still borrows from it
    // expect: 91:15: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    const p = &i;
    while (i > 0) {
        i -= 1;
        if (xs[i] == 0) return 1;
        p.* = k;
    }
    return 0;
}

fn restart(p: *usize, k: usize) void {
    p.* = k;
}

/// The address may also be taken in the loop itself.
fn taken(xs: []const u8, k: usize) u8 {
    // expect: 107:15: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    while (i > 0) {
        i -= 1;
        if (xs[i] == 0) return 1;
        restart(&i, k);
    }
    return 0;
}

fn wrapping(xs: []const u8) u8 {
    // expect: 118:15: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    while (i != 1) {
        i -%= 1;
        if (xs[i] == 0) return 1;
    }
    return 0;
}

fn swapped(xs: []const u8, k: usize) u8 {
    // expect: 129:15: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    var j = k;
    while (i > 0) {
        i -= 1;
        if (xs[i] == 0) return 1;
        i, j = .{ j, i };
    }
    return 0;
}

test "loop counters" {
    const xs = [_]u8{ 1, 2, 3 };
    try std.testing.expectEqual(6, backward(&xs));
    try std.testing.expectEqual(4, upward(&xs, 0));
    _ = nested(&xs);
}

/// One that moves up first and down after it has no bound either.
fn upAndDown(xs: []const u8, up: bool) u8 {
    // expect: 149:15: error: cannot prove i < xs.len (index out of bounds)
    var i = xs.len;
    while (i > 0) {
        if (up) i +|= 2;
        i -= 1;
        if (xs[i] == 0) return 1;
    }
    return 0;
}

/// Adding a signed number may take from the local.
fn signed(start: i32, d: i32, n: u8) i32 {
    // expect: 160:5: error: cannot prove x >= start (assert)
    var x = start;
    var k = n;
    while (k > 0) : (k -= 1) x +|= d;
    assert(x >= start);
    return x;
}

test signed {
    try std.testing.expectEqual(5, signed(1, 2, 2));
    try std.testing.expectEqual(1, upAndDown(&.{ 1, 0 }, false));
}
