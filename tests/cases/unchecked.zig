//! Calls from checked code to functions zct does not check. zct assumes only
//! the callee's signature, so a call gives any value of its return type. The
//! summary counts each such call once, however many paths translate it, and
//! names each callee in a note. A call whose return type zct could only
//! tell by running comptime code is unsupported.
const std = @import("std");
const assert = std.debug.assert;

/// Not annotated, so not checked.
fn parse(s: []const u8) u32 {
    var n: u32 = 0;
    for (s) |c| n +%= c;
    return n;
}

/// Any `u32` has a last digit.
//@ check
fn lastDigit(s: []const u8) u32 {
    return parse(s) % 10;
}

/// `parse` may give `maxInt(u32)`, as far as zct knows.
//@ check
fn successor(s: []const u8) u32 {
    // expect: 29:21: error: cannot prove parse(s) + 1 <= 4294967295 (u32 overflow)
    // expect: 29:21: note: known facts: parse(s) >= 0, parse(s) <= 4294967295
    // expect: 29:21: note: the facts allow parse(s) = 4294967295
    // expect: 29:21: note: to fix: assert a bound at the start of the function, or use '+%'
    return parse(s) + 1;
}

/// Writes the slice: an unchecked callee may write what its arguments reach.
fn fill(xs: []u8) void {
    @memset(xs, 7);
}

/// A call cannot change a slice's length.
//@ check
fn filled(buf: []u8) usize {
    assert(buf.len > 0);
    fill(buf);
    return buf.len - 1;
}

/// The `if` makes two paths through the call, which counts once.
//@ check
fn shifted(flag: bool, s: []const u8) u32 {
    var x: u32 = 0;
    if (flag) x = 1;
    return parse(s) +% x;
}

/// A call in a loop counts once.
//@ check
fn total(items: []const []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i < items.len) : (i += 1) {
        sum +%= parse(items[i]);
    }
    return sum;
}

/// A generic function that is not annotated is not checked either.
fn first(comptime T: type, xs: []const T) T {
    return xs[0];
}

//@ check
fn head(xs: []const u8) u8 {
    assert(xs.len > 0);
    return first(u8, xs);
}

/// A trusted callee has a contract, and its calls are not counted.
//@ trusted
//@ ensures |r| r < 10
fn digit(x: u32) u32 {
    return x % 10;
}

//@ check
fn digitOf(x: u32) u32 {
    // expect: 89:20: error: expected expression, found 'EOF'
    return digit(x) + 1;
}

/// A callee whose annotation does not parse is not checked.
//@ ensures |r| r >
fn half(x: u32) u32 {
    return x / 2;
}

//@ check
fn quarter(x: u32) u32 {
    return half(half(x));
}

fn Pair(comptime T: type) type {
    return struct { a: T, b: T };
}

fn pairOf(x: u8) Pair(u8) {
    return .{ .a = x, .b = x };
}

/// zct finds the struct that `Pair(u8)` returns.
//@ check
fn left(x: u8) u8 {
    const p = pairOf(x);
    return p.a;
}

fn pick(comptime big: bool) if (big) u64 else u8 {
    return 1;
}

/// It does not pick a branch of the `if`.
//@ check
fn one() u64 {
    // expect: 123:12: error: unsupported construct: call of 'pick', whose return type 'if (big) u64 else u8' needs comptime evaluation
    // expect: 123:12: note: to call it from checked code, wrap it in a '//@ trusted' function with a contract
    return pick(true);
}

fn times(comptime n: u8, x: u8) u8 {
    return n *% x;
}

/// A comptime parameter alone does not make the return type unreadable:
/// `times` is like any other callee.
//@ check
fn double(x: u8) u8 {
    return times(2, x);
}

fn pairFrom(comptime T: type, x: T) Pair(T) {
    return .{ .a = x, .b = x };
}

/// It does for a generic function too.
//@ check
fn leftOf(x: u8) u8 {
    return pairFrom(u8, x).a;
}

fn initial(p: [*]const u8) u8 {
    return p[0];
}

/// Only calls of `pick` get its error: `initial`, whose parameter zct
/// cannot read, keeps the plain one.
//@ check
fn opening(s: []const u8, big: bool) u64 {
    // expect: 158:21: error: unsupported construct: call of 'pick', whose return type 'if (big) u64 else u8' needs comptime evaluation
    // expect: 158:21: note: to call it from checked code, wrap it in a '//@ trusted' function with a contract
    // expect: 159:21: error: unsupported construct: field access
    if (big) return pick(true);
    return initial(s.ptr);
}
// expect: 10:1: note: 'parse' is unchecked: zct assumes only its signature where checked code calls it
// expect: 33:1: note: 'fill' is unchecked: zct assumes only its signature where checked code calls it
// expect: 65:1: note: 'first' is unchecked: zct assumes only its signature where checked code calls it
// expect: 78:1: note: 'digit' is trusted: zct does not check its body
// expect: 90:1: note: 'half' is unchecked: zct assumes only its signature where checked code calls it
// expect: 103:1: note: 'pairOf' is unchecked: zct assumes only its signature where checked code calls it
// expect: 126:1: note: 'times' is unchecked: zct assumes only its signature where checked code calls it
// expect: 137:1: note: 'pairFrom' is unchecked: zct assumes only its signature where checked code calls it
// expect: 19:12: note: 'parse' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 41:5: note: 'fill' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 72:12: note: 'first' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 13 functions checked, 0 laws proven, 1 trusted, 11 unchecked calls, 0 calls from unchecked code, 3 ownership gaps

test "each function runs on values that do not trap" {
    const items = [_][]const u8{ "ab", "c" };
    var buf = [_]u8{ 1, 2 };
    _ = lastDigit("ab");
    _ = successor("ab");
    _ = filled(&buf);
    _ = shifted(true, "ab");
    _ = total(&items);
    _ = head("ab");
    _ = digitOf(3);
    _ = quarter(8);
    _ = left(1);
    _ = one();
    _ = double(3);
    _ = leftOf(1);
    _ = opening("ab", true);
    _ = opening("ab", false);
}
