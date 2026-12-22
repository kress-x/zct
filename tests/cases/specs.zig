//! Spec functions (proofs spec): each unfolds where a contract, a claim or
//! ghost code calls it, must end, and must change nothing. Laws also read
//! results that are optionals and error unions.
const std = @import("std");
const assert = std.debug.assert;

//@ spec
//@ decreases xs.len
fn isSorted(xs: []const u8) bool {
    if (xs.len < 2) return true;
    return xs[0] <= xs[1] and isSorted(xs[1..]);
}

//@ check
fn smallest(xs: []const u8) u8 {
    assert(xs.len > 0);
    //@ assert(isSorted(xs));
    return xs[0];
}

/// The claim depends on the precondition, which unfolds.
//@ law
fn smallestOfTwo(xs: []const u8) void {
    assert(xs.len > 1);
    assert(isSorted(xs));
    assert(smallest(xs) <= xs[1]);
}

//@ law
fn smallestIsLess(xs: []const u8) void {
    // expect: 36:5: error: cannot prove smallest(xs) < xs[1] (assert)
    // expect: 36:5: note: known facts: xs[0] >= 0, xs[0] <= 255, xs[1] >= 0, xs[1] <= 255, xs[0] <= xs[1]
    // expect: 36:5: note: the facts allow smallest(xs) = 0, xs[1] = 0, xs[0] = 0
    assert(xs.len > 1);
    assert(isSorted(xs));
    assert(smallest(xs) < xs[1]);
}

//@ law
fn smallestOfAny(xs: []const u8) void {
    // expect: 46:12: error: cannot prove isSorted(xs) (precondition)
    // expect: 46:12: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, xs.len > 0
    // expect: 46:12: note: the facts allow xs.len = 2, xs[0] = 1, xs[1] = 0
    // expect: 17:9: note: precondition of 'smallest' declared here
    assert(xs.len > 0);
    assert(smallest(xs) == xs[0]);
}

/// One step away: the claim about every item takes induction.
//@ law
//@ decreases xs.len
fn smallestOfAll(xs: []const u8, i: usize) void {
    assert(i < xs.len);
    assert(isSorted(xs));
    //@ if (i > 0) smallestOfAll(xs[1..], i - 1);
    assert(xs[0] <= xs[i]);
}

//@ check
//@ ensures |r| isSorted(r)
fn sortedTail(xs: []const u8) []const u8 {
    //@ assert(isSorted(xs));
    if (xs.len == 0) return xs;
    return xs[1..];
}

//@ check
//@ ensures |r| isSorted(r)
fn unsortedTail(xs: []const u8) []const u8 {
    // expect: 73:5: error: cannot prove isSorted(xs) (postcondition)
    // expect: 73:5: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615
    // expect: 73:5: note: the facts allow xs.len = 2, xs[0] = 1, xs[1] = 0
    return xs;
}

/// The postcondition of `sortedTail` gives the precondition of `smallest`.
//@ check
fn second(xs: []const u8) u8 {
    //@ assert(isSorted(xs));
    const t = sortedTail(xs);
    //@ assert(isSorted(t));
    if (t.len == 0) return 0;
    return smallest(t);
}

var calls: u32 = 0;

//@ spec
fn counts(x: u8) bool {
    // expect: 91:5: error: a spec function cannot assign 'calls'
    calls = 1;
    return x == 0;
}

//@ spec
fn readsVariable(x: u8) bool {
    // expect: 96:1: error: the spec function 'readsVariable' may have side effects, or give two calls two results
    return x == calls;
}

//@ spec
fn endless(x: u8) bool {
    // expect: 102:1: error: cannot prove the spec function 'endless' ends: each loop and recursion in it, and in what it calls, needs a 'decreases'
    var i = x;
    while (i > 0) i -= 1;
    return i == 0;
}

/// Ghost code may call only what ends and changes nothing.
//@ check
fn callsCounts(x: u8) u8 {
    // expect: 113:16: error: ghost code cannot call 'counts': it may have side effects, or give two calls two results
    //@ assert(counts(x));
    return x;
}

//@ check
fn callsEndless(x: u8) u8 {
    // expect: 120:16: error: ghost code cannot call 'endless': zct cannot prove that it ends
    //@ assert(endless(x));
    return x;
}

fn plain(x: u8) bool {
    return x == 0;
}

//@ check
fn callsPlain(x: u8) u8 {
    // expect: 131:16: error: ghost code cannot call 'plain': zct does not check it
    //@ assert(plain(x));
    return x;
}

//@ check
fn indexOf(xs: []const u8, v: u8) ?usize {
    if (xs.len > 0 and xs[0] == v) return 0;
    if (xs.len > 1 and xs[1] == v) return 1;
    return null;
}

//@ law
fn indexHolds(xs: []const u8, v: u8) void {
    const i = indexOf(xs, v);
    //@ if (i) |k| assert(xs[k] == v);
    //@ if (i == null and xs.len > 0) assert(xs[0] != v);
    assert(i == null or i.? < 2);
    assert(i == null or xs[i.?] == v);
}

//@ check
fn parse(x: u8) error{TooLarge}!u8 {
    if (x > 9) return error.TooLarge;
    return x;
}

//@ law
fn parseDigit(x: u8) void {
    assert(x < 10);
    const y = parse(x) catch unreachable;
    assert(y == x);
}

//@ law
fn parseAny(x: u8) void {
    // expect: 171:5: error: cannot prove y == x (assert)
    // expect: 171:5: note: known facts: x >= 0, x <= 255, x > 9, x != 0
    // expect: 171:5: note: the facts allow x = 10
    const y = parse(x) catch 0;
    assert(y == x or x > 9);
    assert(y == x);
}

test "the laws hold on samples, and the functions run" {
    smallestOfTwo("abc");
    smallestIsLess("abc");
    smallestOfAny("a");
    for (0..3) |i| smallestOfAll("abb", i);
    indexHolds("ab", 'b');
    indexHolds("ab", 'c');
    parseDigit(9);
    parseAny(0);
    try std.testing.expectEqual('b', second("abc"));
    try std.testing.expectEqualStrings("a", unsortedTail("a"));
    try std.testing.expect(counts(0) and readsVariable(1) and endless(3));
    try std.testing.expectEqual(0, callsCounts(0) + callsEndless(0) + callsPlain(0));
}
