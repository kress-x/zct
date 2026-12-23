//! The summary: after the other messages, one note per trusted function at
//! its `fn` token, then a last line that counts the functions checked and
//! trusted and the calls to unchecked functions (see `unchecked.zig`).
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// zct assumes the contract of a trusted function and does not read its
/// body.
//@ trusted
fn zeroAt(xs: []const u8) usize {
    assert(xs.len > 0);
    return std.mem.indexOfScalar(u8, xs, 0) orelse 0;
}

fn lookup(xs: []const u8) usize {
    assert(xs.len > 0);
    return zeroAt(xs);
}

fn sum(a: u8, b: u8) u8 {
    // expect: 26:14: error: cannot prove a + b <= 255 (u8 overflow)
    // expect: 26:14: note: known facts: a >= 0, a <= 255, b >= 0, b <= 255
    // expect: 26:14: note: the facts allow a = 255, b = 1
    // expect: 26:14: note: to fix: assert a bound at the start of the function, or use '+%'
    return a + b;
}

// expect: 11:1: note: 'zeroAt' is trusted: zct does not check its body
// expect: 18:12: note: 'zeroAt' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 2 functions checked, 0 laws proven, 1 trusted, 0 unchecked calls, 0 calls from unchecked code, 1 ownership gap, laws digest 3c1a92ec

test "each function runs on values that do not trap" {
    const xs = [_]u8{ 1, 0 };
    _ = lookup(&xs);
    _ = sum(1, 2);
}
