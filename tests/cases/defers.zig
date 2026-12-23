//! `defer` and `errdefer` (zig-subset spec): zct copies each `defer` onto
//! every path out of its block, and each `errdefer` onto every path that
//! returns an error from inside it, last one first, as Zig runs them. The
//! deferred code runs after the value of a `return`, and before the
//! postcondition, so an `assert` in it is checked on each of those paths.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The last `defer` runs first: `x = 2` runs before the `assert`.
fn lastFirst(a: u8) u8 {
    var x: u8 = 0;
    defer assert(x == 2);
    defer x = 2;
    if (a > 9) x = 1;
    return a;
}

/// So here the `assert` runs first, and `x` may still be 1.
fn firstLast(a: u8) u8 {
    var x: u8 = 2;
    defer x = 2;
    // expect: 24:11: error: cannot prove x == 2 (assert)
    defer assert(x == 2);
    if (a > 9) x = 1;
    return a;
}

/// A `defer` runs at the end of its block, before the statements after it.
fn endOfBlock(a: u8) u8 {
    var x: u8 = 0;
    {
        defer x = 1;
        x = 2;
    }
    assert(x == 1);
    return a;
}

/// A `defer` in a loop's body runs at the end of each iteration, and on
/// `break` and `continue`.
fn inLoop(xs: []const u8) u8 {
    var n: u8 = 0;
    //@ invariant n == 0
    for (xs) |x| {
        defer n = 0;
        n = 1;
        if (x == 0) continue;
        if (x == 1) break;
    }
    assert(n == 0);
    return n;
}

/// An `errdefer` runs on the paths that return an error, and only there:
/// `x` is 2 when `x == 1` would fail.
fn errorsOnly(a: u8) !u8 {
    var x: u8 = 0;
    errdefer assert(x == 1);
    x = 1;
    if (a == 0) return error.Zero;
    x = 2;
    return a;
}

fn small(a: u8) !u8 {
    if (a >= 10) return error.TooBig;
    return a;
}

/// `try` returns an error, so the `errdefer` runs there, after the `defer`.
fn afterTry(a: u8) !u8 {
    var x: u8 = 0;
    errdefer assert(x == 3);
    defer x = 3;
    x = 1;
    const b = try small(a);
    x = 2;
    return b;
}

/// Each path that returns an error must meet the `errdefer`.
fn failing(a: u8) !u8 {
    var x: u8 = 0;
    // expect: 86:14: error: cannot prove x == 0 (assert)
    errdefer assert(x == 0);
    if (a > 9) {
        x = 1;
        return error.TooBig;
    }
    return a;
}

/// Code an exit skips is not deferred: the `errdefer` after the `return`
/// never runs.
fn notReached(a: u8) !u8 {
    if (a > 9) return error.TooBig;
    errdefer assert(false);
    return a;
}

/// A `return` without a value runs the `defer`s too: `x` is 1 there.
fn bare(a: u8) void {
    var x: u8 = 0;
    // expect: 106:11: error: cannot prove x == 0 (assert)
    defer assert(x == 0);
    if (a > 9) {
        x = 1;
        return;
    }
}

/// So does one in a function that returns `!void`, and neither it nor the
/// end of the body runs an `errdefer`.
fn bareErrors(a: u8) !void {
    var x: u8 = 0;
    // expect: 118:11: error: cannot prove x == 0 (assert)
    defer assert(x == 0);
    errdefer assert(false);
    if (a > 9) {
        x = 1;
        return;
    }
}

/// A function whose result is not an error union never runs an
/// `errdefer`, with or without a value.
fn plain(a: u8) u8 {
    errdefer assert(false);
    if (a > 9) return 9;
    return a;
}

fn plainVoid(a: u8) void {
    errdefer assert(false);
    if (a > 9) return;
}

/// A failed `try` runs the `errdefer`, and zct does not know when `small`
/// fails, so `a` may be anything there.
fn tryFails(a: u8) !u8 {
    // expect: 143:14: error: cannot prove a < 10 (assert)
    errdefer assert(a < 10);
    const b = try small(a);
    return b;
}

/// What the `errdefer` assigns on the path of the failed `try` stays on
/// that path: `x` is still 1 after the `try`.
fn staysOnPath(a: u8) !u8 {
    var x: u8 = 0;
    errdefer x = 2;
    x = 1;
    const b = try small(a);
    assert(x == 1);
    return b;
}

/// A labeled `break` leaves the bodies of both loops, so it runs both of
/// their `defer`s, but not the function's.
fn labeled(xs: []const u8) u8 {
    var n: u8 = 0;
    var k: u8 = 0;
    var m: u8 = 0;
    defer m = 1;
    //@ invariant n == 0
    //@ invariant k == 0
    outer: for (xs) |x| {
        defer n = 0;
        n = 1;
        //@ invariant k == 0
        for (xs) |y| {
            defer k = 0;
            k = 1;
            if (x == y) break :outer;
        }
    }
    assert(n == 0);
    assert(k == 0);
    assert(m == 0);
    return n;
}

/// A `return` inside a loop leaves every block, innermost first: the
/// `defer` in the loop's body runs before the function's.
fn returnInLoop(xs: []const u8) u8 {
    var x: u8 = 0;
    defer assert(x == 2);
    for (xs) |v| {
        defer x = 2;
        if (v == 0) return v;
    }
    x = 2;
    return 1;
}

/// So a `return` inside a loop meets the function's `defer`.
fn returnInLoopFails(xs: []const u8) u8 {
    var x: u8 = 0;
    // expect: 201:11: error: cannot prove x == 0 (assert)
    defer assert(x == 0);
    //@ invariant x == 0
    for (xs) |v| {
        if (v == 0) {
            x = 1;
            return v;
        }
    }
    return 1;
}

/// `catch |e| return e` returns an error, so the `errdefer` runs there,
/// and only there.
fn caught(a: u8) !u8 {
    var x: u8 = 0;
    errdefer assert(x == 1);
    x = 1;
    const b = small(a) catch |e| return e;
    x = 2;
    return b;
}

/// Returning an error union returns an error on one path, which runs the
/// `errdefer`.
fn passOn(a: u8) !u8 {
    var x: u8 = 0;
    // expect: 228:14: error: cannot prove x == 0 (assert)
    errdefer assert(x == 0);
    x = 1;
    return small(a);
}

fn ghostDefer(a: u8) u8 {
    // expect: 235:9: error: unsupported construct: 'defer' in ghost code
    //@ defer assert(a < 10);
    return a;
}

test "each function runs on values that do not trap" {
    _ = lastFirst(3);
    _ = firstLast(3);
    _ = endOfBlock(3);
    _ = inLoop(&.{ 2, 0, 1 });
    _ = try errorsOnly(3);
    _ = errorsOnly(0) catch 0;
    _ = try afterTry(3);
    _ = afterTry(30) catch 0;
    _ = try failing(3);
    _ = try notReached(3);
    bare(3);
    try bareErrors(3);
    _ = plain(3);
    plainVoid(3);
    _ = try tryFails(3);
    _ = try staysOnPath(3);
    _ = labeled(&.{ 1, 2 });
    _ = returnInLoop(&.{ 1, 0 });
    _ = returnInLoopFails(&.{ 1, 2 });
    _ = try caught(3);
    _ = caught(30) catch 0;
    _ = try passOn(3);
    _ = ghostDefer(3);
}
// expect: zct: 21 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
