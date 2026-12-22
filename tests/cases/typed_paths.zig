//! What an expression gives where its type follows from its paths: a `null`
//! prong of an `if` makes an optional, `a orelse b` with an optional `b` is one, a
//! labeled `switch` yields with `break`, and `try` leaves a function that
//! returns an error alone.
const std = @import("std");
const assert = std.debug.assert;

//@ check
fn find(xs: []const u8, x: u8) ?usize {
    const found: ?usize = for (xs, 0..) |y, i| {
        if (y == x) break i;
    } else null;
    return found;
}

/// zct does not find the type of a loop's value from its paths.
//@ check
fn findUntyped(xs: []const u8, x: u8) ?usize {
    // expect: 22:12: error: unsupported construct: 'null' without an optional type
    const found = for (xs, 0..) |y, i| {
        if (y == x) break i;
    } else null;
    return found;
}

//@ check
fn halfOf(x: u8) u8 {
    // expect: 33:28: error: cannot prove h + 128 <= 255 (u8 overflow)
    // expect: 33:28: note: known facts: h >= 0, h <= 255
    // expect: 33:28: note: the facts allow h = 128
    // expect: 33:28: note: to fix: assert a bound at the start of the function, or use '+%'
    const half = if (x % 2 == 0) x / 2 else null;
    if (half) |h| return h + 128;
    return 0;
}

//@ check
fn halfOfWrong(x: u8) u8 {
    // expect: 43:16: error: cannot prove half != null (null unwrap)
    // expect: 43:16: note: known facts: x >= 0, x <= 255, x / 2 >= 0, x / 2 <= x, x / 2 * 2 <= x, x < x / 2 * 2 + 2, x - x / 2 * 2 != 0
    // expect: 43:16: note: to fix: test 'if (half != null)' first, or use 'orelse'
    const half = if (x % 2 == 0) x / 2 else null;
    return half.?;
}

/// The default is an optional too, so the whole may be null.
//@ check
fn either(a: ?u8, b: ?u8) ?u8 {
    return a orelse b;
}

//@ check
fn eitherWrong(a: ?u8, b: ?u8) u8 {
    // expect: 58:13: error: cannot prove x != null (null unwrap)
    // expect: 58:13: note: no known facts share a variable with the claim
    // expect: 58:13: note: to fix: test 'if (x != null)' first, or use 'orelse'
    const x = a orelse b;
    return x.?;
}

/// zct does not keep which of them gave `x` its value.
//@ check
fn eitherHeld(a: ?u8, b: ?u8) u8 {
    // expect: 68:16: error: cannot prove x == y (assert)
    // expect: 68:16: note: known facts: x >= 0, x <= 255, y >= 0, y <= 255
    // expect: 68:16: note: the facts allow y = 0, x = 1
    const x = a orelse b orelse return 0;
    if (a) |y| assert(x == y);
    return x;
}

//@ check
fn kindOf(x: u8) u8 {
    const kind: u8 = blk: switch (x) {
        0 => break :blk 1,
        1...9 => 2,
        else => {
            if (x > 100) break :blk 3;
            break :blk 4;
        },
    };
    assert(kind >= 1 and kind <= 4);
    return kind;
}

/// A `switch` that a `continue` runs again is a loop zct does not check.
//@ check
fn machine(x: u8) u8 {
    // expect: 90:12: error: unsupported construct: 'continue' of a labeled switch
    return again: switch (x) {
        0 => 1,
        else => continue :again 0,
    };
}

const Fault = error{ Low, High };

//@ check
fn inRange(x: u8) Fault!u8 {
    if (x < 10) return error.Low;
    if (x > 20) return error.High;
    return x;
}

/// `try` returns the error itself.
//@ check
fn faultOf(x: u8) Fault {
    const y = try inRange(x);
    if (y < 200) return error.High;
    return error.Low;
}

/// A type declared in the body.
//@ check
fn local(x: u8) u8 {
    // expect: 126:23: error: cannot prove p.a + p.b <= 255 (u8 overflow)
    // expect: 126:23: note: known facts: x >= 0, x <= 255, x >= 9
    // expect: 126:23: note: the facts allow x = 255
    // expect: 126:23: note: to fix: assert a bound at the start of the function, or use '+%'
    const Pair = struct { a: u8, b: u8 };
    const Side = enum { left, right };
    const p: Pair = .{ .a = x, .b = 1 };
    const side: Side = if (x < 9) .left else .right;
    return switch (side) {
        .left => p.a / p.b,
        .right => p.a + p.b,
    };
}

//@ check
fn localWrong(x: u8) u8 {
    // expect: 138:16: error: cannot prove p.a + p.b <= 255 (u8 overflow)
    // expect: 138:16: note: known facts: x >= 0, x <= 255
    // expect: 138:16: note: the facts allow x = 255
    // expect: 138:16: note: to fix: assert a bound at the start of the function, or use '+%'
    const Pair = struct { a: u8, b: u8 };
    const p: Pair = .{ .a = x, .b = 1 };
    return p.a + p.b;
}

fn isSmall(x: u8) bool {
    return x < 10;
}

/// zct cannot state the first assert, but it can state the second.
//@ check
fn digit(x: u8, y: u8) u8 {
    assert(isSmall(x));
    assert(y < 10);
    return y + 1;
}

/// The first of these claims goes unchecked, and the call counts.
//@ check
fn digits() u8 {
    // expect: 160:12: error: cannot prove 10 < 10 (precondition)
    // expect: 160:12: note: known facts: digit(99, 9) >= 0, digit(99, 9) <= 255
    // expect: 149:5: note: precondition of 'digit' declared here
    _ = digit(99, 9);
    return digit(1, 10);
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(1, find("ab", 'b'));
    try expectEqual(1, findUntyped("ab", 'b'));
    try expectEqual(129, halfOf(2));
    try expectEqual(1, halfOfWrong(2));
    try expectEqual(2, either(null, 2));
    try expectEqual(2, eitherWrong(null, 2));
    try expectEqual(1, eitherHeld(1, 2));
    try expectEqual(4, kindOf(50));
    try expectEqual(1, machine(5));
    try expectEqual(error.Low, faultOf(1));
    try expectEqual(1, local(1));
    try expectEqual(2, localWrong(1));
    _ = &digits;
}
// expect: 141:1: note: 'isSmall' is unchecked: zct assumes only its signature where checked code calls it
// expect: 159:9: note: 'digit' has a precondition that zct cannot state, so it does not check it where checked code calls it
// expect: zct: 15 functions checked, 0 trusted, 3 unchecked calls, 0 calls from unchecked code
