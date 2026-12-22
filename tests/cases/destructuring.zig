//@ check
//! A destructuring assigns each part of a tuple or an array to a place of
//! its own. Zig stores the parts of a tuple literal one at a time, so a
//! later part reads what an earlier one wrote.
const std = @import("std");
const assert = std.debug.assert;

fn pair(x: u8) u16 {
    const low, var high: u16 = .{ x, 7 };
    high += 1;
    assert(low == x and high == 8);
    return high + low;
}

fn pairWrong(x: u8) void {
    // expect: 18:5: error: cannot prove low == high (assert)
    const low, const high: u16 = .{ x, 7 };
    assert(low == high);
}

/// The second part reads `a` after the first wrote it: this swaps nothing.
fn swapped(x: u8, y: u8) void {
    var a = x;
    var b = y;
    a, b = .{ b, a };
    assert(a == y and b == y);
}

fn swappedWrong(x: u8, y: u8) void {
    // expect: 34:5: error: cannot prove b == x (assert)
    var a = x;
    var b = y;
    a, b = .{ b, a };
    assert(b == x);
}

/// Each path has its own literal.
fn ordered(x: u8, y: u8) u8 {
    const low, const high = if (x < y) .{ x, y } else .{ y, x };
    return high - low;
}

fn orderedWrong(x: u8, y: u8) u8 {
    // expect: 46:16: error: cannot prove low - high >= 0 (u8 overflow)
    const low, const high = if (x < y) .{ x, y } else .{ y, x };
    return low - high;
}

const Kind = enum { none, one, many };

fn range(kind: Kind) u8 {
    const low: u8, const high: u8 = switch (kind) {
        .none => .{ 0, 0 },
        .one => .{ 1, 1 },
        .many => .{ 2, 9 },
    };
    assert(high <= 9);
    return high - low;
}

/// The items of an array of known length.
fn corners(xs: [3]u8) u8 {
    const a, _, const c = xs;
    if (a > c) return a - c;
    return c - a;
}

/// Zct does not know that they are the items that an index reads.
fn cornersWrong(xs: [3]u8) u8 {
    // expect: 72:14: error: cannot prove c - a >= 0 (u8 overflow)
    const a, _, const c = xs;
    return c - a;
}

/// The places may be fields and items, each with its own claims.
const Point = struct { x: u8, y: u8 };

fn moved(xs: []u8, i: usize) Point {
    // expect: 81:12: error: cannot prove i < xs.len (index out of bounds)
    var p: Point = .{ .x = 0, .y = 0 };
    p.x, xs[i] = .{ 3, 4 };
    assert(p.x == 3 and p.y == 0);
    return p;
}

fn divided(a: u8, b: u8) struct { u8, u8 } {
    if (b == 0) return .{ 0, 0 };
    return .{ a / b, a % b };
}

/// zct reads no tuple types, so the parts may be anything.
fn parts(a: u8) u8 {
    // expect: 96:14: error: cannot prove q + 1 <= 255 (u8 overflow)
    const q: u8, const r: u8 = divided(a, 10);
    if (r < 200) return r + 1;
    return q + 1;
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(9, pair(1));
    pairWrong(7);
    swapped(1, 2);
    swappedWrong(3, 3);
    try expectEqual(2, ordered(3, 1));
    try expectEqual(0, orderedWrong(1, 1));
    try expectEqual(7, range(.many));
    try expectEqual(2, corners(.{ 3, 0, 1 }));
    try expectEqual(1, cornersWrong(.{ 1, 0, 2 }));
    var xs = [_]u8{ 0, 0 };
    try expectEqual(3, moved(&xs, 1).x);
    try expectEqual(5, parts(14));
}
