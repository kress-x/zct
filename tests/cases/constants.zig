//! Constants and variables of a file, and functions with many paths.
//@ check
const std = @import("std");
const assert = std.debug.assert;

const Limits = struct { low: u8, high: u8 = 9 };
const limits: Limits = .{ .low = 1 };
const names = [_][]const u8{ "one", "two" };
const table: [4]u8 = .{ 1, 2, 3, 4 };
const greeting = "hello";
const typed: []const u8 = "hi";
const verbose = false;
const size: usize = 16;
const wider = size * 2;
const mask = (1 << 4 | 0x20) - 1;
const all_names = names.len + 1;
const largest = std.math.maxInt(u8) - @as(u8, 5);
const Grid = struct {
    const rows = 3;
    const cells = rows * 2;
};
const measured = lengths(0);
var calls: u32 = 0;
var last: ?u8 = null;

/// The length of an array or a string is known.
fn lengths(i: usize) usize {
    if (i < names.len) return names[i].len;
    if (i < table.len) return table[i];
    assert(typed.len == 2);
    assert(size == 16);
    return i;
}

/// zct does not know what the array holds.
fn itemWrong() void {
    // expect: 39:5: error: cannot prove table[0] == 1 (assert)
    touch();
    assert(table[0] == 1);
}

fn pastEnd(n: usize) u8 {
    // expect: 44:17: error: cannot prove n % size < 4 (index out of bounds)
    return table[n % size];
}

/// A constant is the same value each time, so a test of it holds.
fn same() u8 {
    if (limits.low > 9) return 0;
    if (verbose) return 1;
    touch();
    assert(!verbose);
    return limits.low + limits.high / 2;
}

fn touch() void {}

/// zct works out constants made of integers, as Zig does at compile time.
fn folded(xs: *const [Grid.cells]u8, ys: *const [wider]u8) u8 {
    touch();
    assert(wider == 32 and mask == 47 and all_names == 3 and largest == 250);
    return xs[Grid.cells - 1] +% ys[size + 15];
}

fn foldedWrong(xs: *const [Grid.cells]u8, i: usize) u8 {
    // expect: 68:14: error: cannot prove i < 6 (index out of bounds)
    if (i > Grid.cells) return 0;
    return xs[i];
}

/// It does not run functions, so `measured` is any value.
fn measuredWrong() void {
    // expect: 75:5: error: cannot prove measured == 3 (assert)
    touch();
    assert(measured == 3);
}

/// Any function may write a variable, and zct keeps nothing about it.
fn variable() void {
    // expect: 82:5: error: cannot prove calls <= 3 (assert)
    if (calls > 3) return;
    assert(calls <= 3);
}

fn variableHeld() u8 {
    const x = last orelse return 0;
    return x;
}

/// Only the type of a string constant with no type is known.
fn string(i: usize) u8 {
    if (i >= greeting.len) return 0;
    return greeting[i];
}

const Counter = struct {
    n: u8,

    const start: Counter = .{ .n = 0 };
    const most = 9;

    fn next(c: Counter) Counter {
        if (c.n >= most) return start;
        return .{ .n = c.n + 1 };
    }
};

/// Each `if` doubles the paths. Past a limit zct merges them after it, and
/// from there it knows of `n`, which they assign, only its type.
fn many(a: u8, b: u8) u8 {
    var n: u8 = 0;
    const m = b / 2;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    assert(m < 128);
    return n;
}

fn manyWrong(a: u8) u8 {
    // expect: 144:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    var n: u8 = 1;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    return n + 1;
}

/// A write on one path is a write after they merge.
fn manyWrites(a: u8, xs: []u8) void {
    // expect: 166:5: error: cannot prove xs[0] == first (assert)
    var n: u8 = 0;
    if (xs.len == 0) return;
    const first = xs[0];
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    if (a < 2) xs[0] = 7;
    assert(xs[0] == first);
}

/// What holds before the paths part holds after.
fn manyKept(a: u8, xs: []u8) u8 {
    var n: u8 = 0;
    if (xs.len < 2) return 0;
    const first = xs[0];
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    assert(xs[0] == first);
    return xs[1] +% n;
}

/// A path that leaves does not merge.
fn manyLeave(a: u8, b: u8) u8 {
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    if (b == 0) return n;
    if (a > 0) {
        n = 1;
    } else {
        n = 2;
    }
    return a / b;
}

/// Nor do the paths that pass a test which leaves: the code after it relies
/// on what each of them knows.
fn manyGuarded(a: u8, b: bool, xs: []const u8) u8 {
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    if (b or xs.len != 2) return n;
    return xs[1];
}

fn manyGuardedWrong(a: u8, b: bool, xs: []const u8) u8 {
    // expect: 250:14: error: cannot prove 1 < xs.len (index out of bounds)
    var n: u8 = 0;
    if (a == 1) n +%= 1;
    if (a == 2) n +%= 2;
    if (a == 3) n +%= 3;
    if (a == 4) n +%= 4;
    if (a == 5) n +%= 5;
    if (a == 6) n +%= 6;
    if (a == 7) n +%= 7;
    if (a == 8) n +%= 8;
    if (a == 9) n +%= 9;
    if (a == 10) n +%= 10;
    if (a == 11) n +%= 11;
    if (a == 12) n +%= 12;
    if (b and xs.len != 2) return n;
    return xs[1];
}

test {
    try std.testing.expectEqual(2, manyGuarded(1, false, &.{ 1, 2 }));
    try std.testing.expectEqual(3, lengths(0));
    try std.testing.expectEqual(16, lengths(16));
    try std.testing.expectEqual(5, same());
    variable();
    itemWrong();
    try std.testing.expectEqual(4, folded(&@splat(2), &@splat(2)));
    try std.testing.expectEqual(2, foldedWrong(&@splat(2), 5));
    measuredWrong();
    calls = 1;
    last = 4;
    try std.testing.expectEqual(4, variableHeld());
    try std.testing.expectEqual('h', string(0));
    try std.testing.expectEqual(1, Counter.start.next().n);
    try std.testing.expectEqual(2, many(2, 4));
    try std.testing.expectEqual(4, manyWrong(2));
    var xs = [_]u8{ 1, 2 };
    manyWrites(2, &xs);
    try std.testing.expectEqual(4, manyKept(2, &xs));
    try std.testing.expectEqual(1, manyLeave(4, 4));
}

comptime {
    _ = &pastEnd;
}

const bits = struct {
    const both = 0b101 | 0b110;
    const either = 0b101 ^ 0b110;
    const halved = 41 >> 2;
    const left_over = 17 % 5;
    const below_zero = -6 / 2;
    const rounded = -5 >> 1;
    const low = -1 & 15;
};

/// Each operator has its own value.
fn operators(x: u8) u8 {
    if (x > 200) return 0;
    touch();
    assert(bits.both == 7 and bits.either == 3 and bits.halved == 10);
    assert(bits.left_over == 2 and bits.below_zero == -3);
    assert(bits.rounded == -3 and bits.low == 15);
    return x + bits.both;
}

test operators {
    try std.testing.expectEqual(8, operators(1));
}
