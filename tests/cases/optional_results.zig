//! Postconditions of functions that return an optional: `|r|` names the
//! payload, as a capture of `if` does, and nothing is claimed of a `null`.
//@ check
const std = @import("std");
const assert = std.debug.assert;

//@ ensures |r| r < xs.len
fn find(xs: []const u8, x: u8) ?usize {
    for (xs, 0..) |y, i| if (y == x) return i;
    return null;
}

/// The caller may use it wherever it unwraps the result.
fn callers(xs: []const u8) u8 {
    if (find(xs, 1)) |i| return xs[i];
    const second = find(xs, 2);
    if (second != null) return xs[second.?];
    const third = find(xs, 3) orelse return 0;
    return xs[third];
}

fn otherSlice(xs: []const u8, ys: []const u8) u8 {
    // expect: 25:14: error: cannot prove i < ys.len (index out of bounds)
    const i = find(xs, 3) orelse return 0;
    return ys[i];
}

/// A default need not meet it.
fn defaulted(xs: []const u8) u8 {
    // expect: 31:14: error: cannot prove (find(xs, 3) orelse 0) < xs.len (index out of bounds)
    return xs[find(xs, 3) orelse 0];
}

//@ ensures |r| r < xs.len
fn wrongReturn(xs: []const u8, x: u8) ?usize {
    // expect: 37:38: error: cannot prove (i + 1) < xs.len (postcondition)
    for (xs, 0..) |y, i| if (y == x) return i + 1;
    return null;
}

//@ ensures |r| r < xs.len
fn forwarded(xs: []const u8) ?usize {
    return find(xs, 3);
}

//@ ensures |r| r < 2
fn forwardedWrong(xs: []const u8) ?usize {
    // expect: 49:5: error: cannot prove find(xs, 3).? < 2 (postcondition)
    return find(xs, 3);
}

/// The paths of an `if` or `switch` that gives the result return apart.
//@ ensures |r| r < xs.len
fn chosen(xs: []const u8, n: u8) ?usize {
    return switch (n) {
        0 => null,
        else => if (n < xs.len) n else null,
    };
}

//@ ensures |r| r < xs.len
fn chosenWrong(xs: []const u8, i: usize) ?usize {
    // expect: 64:5: error: cannot prove (if (i <= xs.len) i else null).? < xs.len (postcondition)
    return if (i <= xs.len) i else null;
}

//@ ensures |r| r < xs.len
fn tested(xs: []const u8, x: ?usize) ?usize {
    if (x == null) return null;
    if (x.? >= xs.len) return null;
    return x;
}

//@ ensures |r| r < xs.len
fn untested(xs: []const u8, x: ?usize) ?usize {
    // expect: 78:5: error: cannot prove x.? < xs.len (postcondition)
    _ = xs;
    return x;
}

/// `|r|` names the payload of an `E!?T` too.
//@ ensures |r| r < xs.len
fn findBig(xs: []const u8, x: u8) error{Small}!?usize {
    if (x == 0) return error.Small;
    if (x == 1) return null;
    return find(xs, x);
}

//@ ensures |r| r < 2
fn findBigWrong(xs: []const u8, x: u8) error{Small}!?usize {
    // expect: 93:5: error: cannot prove find(xs, x).? < 2 (postcondition)
    if (x == 0) return error.Small;
    return find(xs, x);
}

fn bigCallers(xs: []const u8) !u8 {
    if (try findBig(xs, 3)) |i| return xs[i];
    const i = try findBig(xs, 4) orelse return 0;
    return xs[i];
}

fn bigOther(xs: []const u8, ys: []const u8) !u8 {
    // expect: 105:14: error: cannot prove i < ys.len (index out of bounds)
    const i = try findBig(xs, 4) orelse return 0;
    return ys[i];
}

test "optional results" {
    const xs = [_]u8{ 1, 2, 3 };
    try std.testing.expectEqual(1, callers(&xs));
    try std.testing.expectEqual(2, forwarded(&xs));
    try std.testing.expectEqual(null, chosen(&xs, 3));
    try std.testing.expectEqual(2, chosen(&xs, 2));
    try std.testing.expectEqual(null, tested(&xs, 3));
    try std.testing.expectEqual(3, bigCallers(&xs));
}
