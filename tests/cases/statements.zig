//! How zct follows a function's statements: each path through its `if`s
//! and `switch`es is checked under the conditions that lead to it, a `var`
//! stands for its latest value, and a called function is any function of
//! its signature until contracts come. Provisional name.
//@ check
const std = @import("std");

/// The branch condition proves `i < xs.len`, so `i + 1` cannot overflow.
fn next(xs: []const u8, i: usize) usize {
    if (i < xs.len) return i + 1;
    return i;
}

/// `i <= xs.len` allows `i` to be the largest `usize`.
fn nextOrEnd(xs: []const u8, i: usize) usize {
    // expect: 17:31: error: cannot prove i + 1 <= 18446744073709551615 (usize overflow)
    if (i <= xs.len) return i + 1;
    return i;
}

/// Each path counts at most three.
fn count(a: bool, b: bool, c: bool) u8 {
    var n: u8 = 0;
    if (a) n += 1;
    if (b) n += 1;
    if (c) n += 1;
    return n;
}

fn twice(x: u8) u8 {
    var r = x;
    // expect: 33:7: error: cannot prove r + x <= 255 (u8 overflow)
    r += x;
    return r;
}

/// After the `if`, `j` is 0 or an index of `xs`.
fn clampIndex(xs: []const u8, i: usize) usize {
    var j = i;
    if (j >= xs.len) j = 0;
    return j + 1;
}

fn halve(x: u8) u8 {
    var r = x;
    r /= 2;
    {
        const s = r + 1;
        if (s > 100) return s;
    }
    return r;
}

fn sign(x: i32) i8 {
    if (x < 0) {
        return -1;
    } else if (x == 0) {
        return 0;
    } else {
        return 1;
    }
}

/// `!` and `and` decide one condition after the other.
fn step(xs: []const u8, i: usize, done: bool) usize {
    if (!done and i < xs.len) return i + 1;
    return i;
}

/// Past the `or`, both of its conditions are false.
fn after(xs: []const u8, i: usize) usize {
    if (i >= xs.len or i == 0) return 0;
    return i + 1;
}

/// A `u8` other than 255 is at most 254.
fn notMax(x: u8) u8 {
    if (x != 255) return x + 1;
    return x;
}

fn less(a: u8, b: u8) bool {
    return a < b;
}

const Color = enum { red, green, blue };

fn code(c: Color) u8 {
    return switch (c) {
        .red => 1,
        .green => 2,
        .blue => 3,
    };
}

fn warm(c: Color) bool {
    switch (c) {
        .red => return true,
        .green, Color.blue => return false,
    }
}

fn isRed(c: Color) bool {
    return c == .red;
}

fn pick(flag: bool, a: u8, b: u8) u8 {
    switch (flag) {
        true => return a,
        false => return b,
    }
}

/// A prong of a `switch` on an integer knows which values reach it.
fn weight(c: u8) u8 {
    switch (c) {
        'a', 'e', 'i', 'o', 'u' => return 2,
        '0'...'9' => return c + 1,
        // expect: 120:26: error: cannot prove c + 1 <= 255 (u8 overflow)
        else => return c + 1,
    }
}

/// The joined value keeps the range of its type, `u8`, so `m + 1` fits a
/// `u16`.
fn larger(a: u8, b: u8) u16 {
    const m = if (a < b) b else a;
    const w: u16 = m;
    return w + 1;
}

fn widen(x: u8) u16 {
    const w: u16 = x;
    return w + 1;
}

/// `widen` is any function from `u8` to `u16` until contracts come.
fn widenTwice(x: u8) u16 {
    const y = widen(x);
    // expect: 141:14: error: cannot prove y + 1 <= 65535 (u16 overflow)
    return y + 1;
}

fn ignore(x: u8) void {
    _ = x;
}

fn same(x: u8) u8 {
    ignore(x);
    return x;
}

test "the checked functions run as plain Zig" {
    const xs = [_]u8{ 1, 2, 3 };
    try std.testing.expectEqual(1, next(&xs, 0));
    try std.testing.expectEqual(4, nextOrEnd(&xs, 3));
    try std.testing.expectEqual(2, count(true, false, true));
    try std.testing.expectEqual(4, twice(2));
    try std.testing.expectEqual(1, clampIndex(&xs, 5));
    try std.testing.expectEqual(5, halve(10));
    try std.testing.expectEqual(-1, sign(-7));
    try std.testing.expectEqual(1, step(&xs, 0, false));
    try std.testing.expectEqual(0, after(&xs, 0));
    try std.testing.expectEqual(255, notMax(254));
    try std.testing.expect(less(1, 2));
    try std.testing.expectEqual(2, code(.green));
    try std.testing.expect(warm(.red));
    try std.testing.expect(!isRed(.blue));
    try std.testing.expectEqual(3, pick(false, 2, 3));
    try std.testing.expectEqual('6', weight('5'));
    try std.testing.expectEqual(4, larger(3, 2));
    try std.testing.expectEqual(4, widenTwice(2));
    try std.testing.expectEqual(7, same(7));
}
