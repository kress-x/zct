//! Laws and lemmas (proofs spec): what they may hold, their hypotheses and
//! claims, what unfolds in them, and the proof steps in their ghost code. The
//! tests at the end run each law that holds, as `zig build test` does.
const std = @import("std");
const assert = std.debug.assert;

//@ check
fn get(xs: []const u8, i: usize) u8 {
    assert(i < xs.len);
    return xs[i];
}

/// The call of `get` unfolds, so the law needs no proof. The first assert is
/// its hypothesis, which `get` needs.
//@ law
fn getFirst(xs: []const u8) void {
    assert(xs.len > 0);
    assert(get(xs, 0) == xs[0]);
}

/// Without the hypothesis, the law may not call `get`.
//@ law
fn getFirstOfAny(xs: []const u8) void {
    // expect: 25:12: error: cannot prove 0 < xs.len (precondition)
    assert(get(xs, 0) == xs[0]);
}

//@ ensures |n| n <= xs.len
//@ decreases xs.len
fn count(xs: []const u8, v: u8) usize {
    if (xs.len == 0) return 0;
    const rest = count(xs[1..], v);
    return if (xs[0] == v) rest + 1 else rest;
}

/// False for an empty slice, and for one that holds only `v`.
//@ law
fn countLess(xs: []const u8, v: u8) void {
    // expect: 40:5: error: cannot prove count(xs, v) < xs.len (assert)
    assert(count(xs, v) < xs.len);
}

/// Induction: the ghost call on the shorter slice gives the claim about it.
//@ law
//@ decreases xs.len
fn countTwo(xs: []const u8, v: u8, w: u8) void {
    assert(v != w);
    //@ if (xs.len > 0) countTwo(xs[1..], v, w);
    assert(count(xs, v) + count(xs, w) <= xs.len);
}

/// Without the induction step the claim about the rest of `xs` is missing.
//@ law
fn countTwoAlone(xs: []const u8, v: u8, w: u8) void {
    // expect: 57:5: error: cannot prove count(xs, v) + count(xs, w) <= xs.len (assert)
    assert(v != w);
    assert(count(xs, v) + count(xs, w) <= xs.len);
}

/// A call on the same slice would prove anything.
//@ law
//@ decreases xs.len
fn countTwoCircular(xs: []const u8, v: u8, w: u8) void {
    // expect: 65:9: error: cannot prove xs.len < xs.len (recursion measure)
    //@ countTwoCircular(xs, v, w);
    assert(count(xs, v) + count(xs, w) < xs.len);
}

/// Nor may a law call itself with nothing said about what decreases.
//@ law
fn countTwoEndless(xs: []const u8, v: u8, w: u8) void {
    // expect: 73:25: error: cannot prove the recursion ends: 'countTwoEndless' has no 'decreases'
    //@ if (xs.len > 0) countTwoEndless(xs[1..], v, w);
    assert(count(xs, v) + count(xs, w) < xs.len);
}

/// A step of the next law's proof.
//@ lemma
fn countOne(x: u8, v: u8) void {
    const one = [1]u8{x};
    //@ if (x == v) assert(count(one[1..], v) == 0);
    assert(count(&one, v) <= 1);
}

/// Another law's claims are facts after a ghost call of it, once its
/// hypotheses hold.
//@ law
fn countTwoFirst(xs: []const u8, w: u8) void {
    assert(xs.len > 0);
    assert(w != xs[0]);
    //@ countTwo(xs, xs[0], w);
    assert(count(xs, xs[0]) + count(xs, w) <= xs.len);
}

/// Ghost code before the asserts proves nothing by itself: it is a step,
/// not a hypothesis, and so `zct laws` need not show it. The asserts after
/// it are claims.
//@ law
fn stepFirst(x: u8) void {
    // expect: 101:9: error: cannot prove x < 10 (assert)
    //@ assert(x < 10);
    assert(x < 20);
    assert(x < 30);
}

/// The called law's hypothesis is an obligation of the call.
//@ law
fn countTwoSame(xs: []const u8, w: u8) void {
    // expect: 111:9: error: cannot prove xs[0] != w (hypothesis)
    assert(xs.len > 0);
    //@ countTwo(xs, xs[0], w);
    assert(count(xs, xs[0]) + count(xs, w) <= xs.len);
}

//@ check
fn clamp(x: u8, most: u8) u8 {
    return if (x > most) most else x;
}

/// Each branch of a ghost `if` or `switch` knows its condition.
//@ law
fn clampTwice(x: u8, most: u8) void {
    // expect: 131:21: error: cannot prove most > 1 (assert)
    //@ if (x > most) {
    //@     assert(clamp(x, most) == most);
    //@ } else {
    //@     assert(clamp(x, most) == x);
    //@ }
    //@ switch (most) {
    //@     0 => assert(clamp(x, most) == 0),
    //@     else => assert(most > 1),
    //@ }
    assert(clamp(clamp(x, most), most) == clamp(x, most));
}

/// Ends for every `x`, but zct is not told why, so its body stays its own.
//@ check
fn drop(x: u8) u8 {
    var i = x;
    while (i > 0) i -= 1;
    return i;
}

//@ law
fn dropIsZero(x: u8) void {
    // expect: 147:5: error: cannot prove drop(x) == 0 (assert)
    assert(drop(x) == 0);
}

/// A law's arithmetic is exact, as ghost code's is: no sum here overflows.
//@ law
fn sumsAreExact(x: u8, y: u8) void {
    // expect: 156:9: error: cannot prove x + y <= 509 (assert)
    assert((@as(u16, x) + y) * 2 == 2 * @as(u16, x) + 2 * @as(u16, y));
    //@ assert(x + y <= 510);
    //@ assert(x + y <= 509);
}

//@ law
fn hasVariable(x: u8) void {
    // expect: 162:5: error: a law holds only 'const' declarations, 'assert' calls and ghost code
    var y = x;
    y = x;
    assert(y == x);
}

//@ law
fn hasCall(xs: []const u8, v: u8) void {
    // expect: 170:5: error: a law holds only 'const' declarations, 'assert' calls and ghost code
    _ = count(xs, v);
    assert(true);
}

//@ law
fn returnsByte(x: u8) u8 {
    // expect: 175:23: error: a law returns 'void'
    assert(x < 10);
    return x;
}

/// `xs[1..][i]` is `xs[i + 1]`, and `xs[1..][1..]` is `xs[2..]`.
//@ law
fn partsOfParts(xs: []const u8, i: usize, v: u8) void {
    // expect: 191:5: error: cannot prove count(xs[1..], v) == count(xs, v) (assert)
    assert(xs.len > 2);
    assert(i > 0 and i < xs.len);
    assert(xs[1..][i - 1] == xs[i]);
    assert(xs[1..][1..].len == xs.len - 2);
    assert(count(xs[1..][1..], v) == count(xs[2..], v));
    assert(count(xs[0..], v) == count(xs, v));
    assert(count(xs[1..], v) == count(xs, v));
}

/// Equal indexes name one element.
//@ law
fn sameIndex(xs: []const u8, i: usize, j: usize) void {
    assert(i < xs.len);
    assert(i <= j and j <= i);
    assert(xs[i] == xs[j]);
}

/// Ordinary code may not lean on a claim that is not proven for its values.
//@ check
fn secondOf(xs: []const u8) u8 {
    // expect: 206:9: error: cannot prove xs.len > 0 (hypothesis)
    //@ getFirst(xs);
    return if (xs.len > 1) xs[1] else 0;
}

/// Checks that a law's claims reach ordinary code.
//@ check
fn otherCount(xs: []const u8, v: u8, w: u8) usize {
    assert(v != w);
    const a = count(xs, v);
    const b = count(xs, w);
    //@ countTwo(xs, v, w);
    return xs.len - a - b;
}

test "the laws hold on samples" {
    getFirst("ab");
    getFirstOfAny("ab");
    countLess("ab", 'a');
    countTwo("abcab", 'a', 'b');
    countTwo("", 'a', 'b');
    countTwoAlone("abcab", 'a', 'b');
    countTwoCircular("abc", 'a', 'b');
    countTwoEndless("abc", 'a', 'b');
    countOne('a', 'a');
    countOne('a', 'b');
    countTwoFirst("abcab", 'c');
    stepFirst(3);
    countTwoSame("abcab", 'c');
    for ([_]u8{ 0, 1, 2, 255 }) |most| clampTwice(2, most);
    dropIsZero(3);
    sumsAreExact(255, 255);
    partsOfParts("abcd", 2, 'z');
    sameIndex("abc", 1, 1);
    hasVariable(1);
    hasCall("ab", 'a');
    _ = returnsByte(1);
    try std.testing.expectEqual(1, otherCount("abc", 'a', 'b'));
    try std.testing.expectEqual('b', secondOf("ab"));
}
