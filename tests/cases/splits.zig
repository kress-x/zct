//@ check
//! A part of a statement that may leave it, such as a `try` in an argument
//! or a `return` in a prong: each path goes on with the rest of the
//! statement, where the parts before it keep their values.
const std = @import("std");
const assert = std.debug.assert;

const Error = error{ Odd, Big };

/// Half of `n`.
//@ ensures |r| r <= n and n < 2 * r + 2
fn half(n: u32) Error!u32 {
    if (n % 2 != 0) return error.Odd;
    return n / 2;
}

//@ ensures |r| r <= 200
fn add(a: u32, b: u32) u32 {
    assert(a <= 100);
    assert(b <= 100);
    return a + b;
}

/// A `try` may be an argument or an operand.
fn arguments(a: u32, b: u32) Error!u32 {
    if (a > 100 or b > 100) return error.Big;
    return add(try half(a), try half(b)) + try half(a);
}

/// ... and gives its call's postcondition: nothing bounds `b`.
fn unbounded(a: u32, b: u32) Error!u32 {
    // expect: 34:12: error: cannot prove (try half(b)) <= 100 (precondition)
    if (a > 100) return error.Big;
    return add(try half(a), try half(b));
}

/// The left operand is read before the call on the right changes it.
//@ ensures |r| r == 1
fn bump(x: *u32) Error!u32 {
    if (x.* > 10) return error.Big;
    x.* += 1;
    return 1;
}

fn readFirst() Error!u32 {
    var x: u32 = 5;
    const sum = x + try bump(&x);
    assert(sum == 6);
    return sum + @min(x, 6);
}

fn compound(p: *u32) Error!void {
    p.* = 5;
    p.* += try bump(p);
    assert(p.* == 6);
}

/// In a condition, and in the right side of `and`.
fn conditions(a: u32) Error!u32 {
    if (a < 50 and try half(a) > 20) {
        assert(a > 20);
        return a - 21;
    }
    if (try half(a) == 0) return 0;
    return 1;
}

/// In a prong of an `if` or `switch` that yields a value.
fn prongs(a: u32, k: enum { half, same, none }) Error!u32 {
    const x = if (a > 100) return error.Big else a;
    assert(x <= 100);
    const y: u32 = switch (k) {
        .half => try half(x),
        .same => x,
        .none => return 0,
    };
    assert(y <= 100);
    return x + y;
}

/// In an item of a struct literal, after which `errdefer` still runs.
const Pair = struct { left: u32, right: u32 };

fn pair(a: u32, count: *u32) Error!Pair {
    count.* = 1;
    errdefer count.* = 0;
    return .{ .left = try half(a), .right = a };
}

/// `orelse` and `catch` whose right side leaves, inside an expression.
fn leaves(a: ?u32, b: u32) u32 {
    const sum = @as(u32, 1) + @min(a orelse return 0, 9);
    assert(a != null);
    return sum + @min(half(b) catch return 1, 9);
}

/// A `return` or `break` whose value is a prong.
fn orReturn(xs: []const u32) u32 {
    var last: u32 = 0;
    for (xs) |x| {
        last = if (x == 0) break else @min(x, 5);
        assert(last <= 5);
    }
    return last;
}

/// A block that yields a value.
fn block(a: u32) u32 {
    const x: u32 = x: {
        if (a > 10) break :x 10;
        break :x a;
    };
    assert(x <= 10);
    return x + 1;
}

/// ... runs its deferred code first, after the value is read.
fn blockDefers(a: u32) u32 {
    var n: u32 = 0;
    const x: u32 = x: {
        defer n = 7;
        if (a > 10) break :x n;
        break :x 1;
    };
    assert(x <= 1);
    assert(n == 7);
    return x;
}

/// A labeled block that is a statement.
fn blockStatement(a: u32) u32 {
    var x = a;
    cap: {
        if (x <= 10) break :cap;
        x = 10;
    }
    assert(x <= 10);
    return x;
}

/// A loop that yields a value.
fn find(xs: []const u32, x: u32) ?usize {
    return for (xs, 0..) |item, i| {
        if (item == x) break i;
    } else null;
}

fn findOr(xs: []const u32, x: u32) usize {
    const i = for (xs, 0..) |item, i| {
        if (item == x) break i;
    } else return 0;
    assert(xs[i] == x);
    return i;
}

/// A `while` loop may capture an optional or what an error union holds.
const Down = struct {
    n: u32,

    fn next(d: *Down) ?u32 {
        if (d.n == 0) return null;
        d.n -= 1;
        return d.n;
    }

    fn step(d: *Down) Error!u32 {
        if (d.n == 0) return error.Odd;
        d.n -= 1;
        return d.n;
    }
};

fn whileCaptures(start: u32) u32 {
    var d: Down = .{ .n = start };
    var count: u32 = 0;
    //@ invariant count <= 9
    while (d.next()) |n| {
        if (n > 5) count = @min(n, 9);
    }
    return count;
}

fn ifErrors(start: u32) u32 {
    var d: Down = .{ .n = start };
    if (d.step()) |n| return n else |_| {
        return 0;
    }
}

/// Claims that do not hold on every path.
fn wrongSum() Error!void {
    // expect: 195:5: error: cannot prove sum == 7 (assert)
    var x: u32 = 5;
    const sum = x + try bump(&x);
    assert(sum == 7);
}

fn wrongBlock(a: u32) void {
    // expect: 206:5: error: cannot prove y == 1 (assert)
    var x: u32 = 5;
    const y: u32 = y: {
        defer x = 3;
        if (a > 10) break :y x;
        break :y 1;
    };
    assert(y == 1);
}

fn wrongDefer(a: u32) void {
    // expect: 217:5: error: cannot prove x == 5 or y == 6 (assert)
    var x: u32 = 5;
    const y: u32 = y: {
        defer x = 3;
        if (a > 10) break :y x;
        break :y 1;
    };
    assert(x == 5 or y == 6);
}

fn wrongProng(a: u32) Error!u32 {
    // expect: 222:49: error: cannot prove try half(if (a > 4) a else return 0) - 3 >= 0 (u32 overflow)
    return try half(if (a > 4) a else return 0) - 3;
}

fn wrongLoop(xs: []const u32, x: u32) u32 {
    // expect: 230:14: error: cannot prove i < xs.len (index out of bounds)
    const i = for (xs, 0..) |item, i| {
        if (item == x) break i;
    } else xs.len;
    return xs[i];
}

fn wrongAnd(a: u32) Error!u32 {
    // expect: 235:46: error: cannot prove a - 21 >= 0 (u32 overflow)
    if (a < 50 or try half(a) > 20) return a - 21;
    return 0;
}

test {
    try std.testing.expectEqual(11, arguments(6, 10));
    try std.testing.expectError(error.Odd, arguments(6, 9));
    try std.testing.expectEqual(5, unbounded(4, 6));
    try std.testing.expectEqual(12, readFirst());
    var n: u32 = 0;
    try compound(&n);
    try std.testing.expectEqual(6, n);
    try std.testing.expectEqual(21, conditions(42));
    try std.testing.expectEqual(30, prongs(20, .half));
    try std.testing.expectError(error.Odd, pair(3, &n));
    try std.testing.expectEqual(0, n);
    try std.testing.expectEqual(12, leaves(4, 14));
    try std.testing.expectEqual(5, orReturn(&.{ 7, 0, 2 }));
    try std.testing.expectEqual(11, block(40));
    try std.testing.expectEqual(0, blockDefers(40));
    try std.testing.expectEqual(10, blockStatement(40));
    try std.testing.expectEqual(1, find(&.{ 7, 0, 2 }, 0));
    try std.testing.expectEqual(2, findOr(&.{ 7, 0, 2 }, 2));
    try std.testing.expectEqual(6, whileCaptures(9));
    try std.testing.expectEqual(3, ifErrors(4));
}
