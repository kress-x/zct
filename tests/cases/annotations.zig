//! Annotations zct accepts: each word where it belongs, in any order with
//! doc comments, ghost code, and a ghost call to a function named like a word.
//! The checker does not handle most of them yet, nor most of the code, so
//! each function stops at its first such construct with an error.
//@ check
const std = @import("std");
// An empty annotation line is nothing.
//@
const assert = std.debug.assert;

// expect: 13:5: error: unsupported construct: 'ensures'
// expect: 15:14: error: unsupported construct: type '[]const u8'
//@ ensures |r| r <= xs.len
/// Counts the bytes of `xs` equal to `v`.
fn count(xs: []const u8, v: u8) usize {
    var r: usize = 0;
    //@ invariant |n| r <= n
    for (xs) |x| {
        if (x == v) r += 1;
    }
    return r;
}

// expect: 27:5: error: unsupported construct: 'decreases'
// expect: 28:17: error: unsupported construct: type '[]const u8'
/// Whether `xs` holds `v`.
//@ decreases xs.len
fn contains(xs: []const u8, v: u8) bool {
    if (xs.len == 0) return false;
    return xs[0] == v or contains(xs[1..], v);
}

// expect: 34:13: error: unsupported construct: type '[]const u8'
fn last(xs: []const u8) u8 {
    assert(xs.len > 0);
    var i: usize = 0;
    //@ decreases xs.len - i
    while (i + 1 < xs.len) : (i += 1) {
        //@ assert(i + 1 < xs.len);
    }
    //@ assert(i < xs.len);
    return xs[i];
}

// expect: 47:5: error: unsupported construct: 'spec'
/// Whether `x` is the value of a decimal digit.
//@ spec
fn check(x: u8) bool {
    return x < 10;
}

// expect: 54:5: error: unsupported construct: call
fn digit(x: u8) u8 {
    assert(x < 10);
    //@ if (x < 10) {
    //@     assert(@"check"(x));
    //@ }
    return '0' + x;
}

/// Stands in for code zct cannot read: its contract is assumed.
//@ trusted
//@ ensures |r| r < 10
fn someDigit() u8 {
    return 7;
}

// expect: 70:5: error: unsupported construct: 'ensures'
//@ check
//@ ensures |r| r == x
pub inline fn same(x: u8) u8 {
    return x;
}

// expect: 76:5: error: unsupported construct: 'ensures'
//@ ensures |r| r == 0
export fn zero() u8 {
    return 0;
}

// expect: 82:5: error: unsupported construct: 'ensures'
//@ ensures |r| r == 1
noinline fn one() u8 {
    return 1;
}

// expect: 88:5: error: unsupported construct: 'lemma'
//@ lemma
fn countOfNothing(v: u8) void {
    assert(count(&.{}, v) == 0);
}

// expect: 94:5: error: unsupported construct: 'law'
//@ law
fn countIsBounded(xs: []const u8, v: u8) void {
    assert(count(xs, v) <= xs.len);
}

test "the annotated functions run as plain Zig" {
    try std.testing.expectEqual(@as(usize, 2), count("abca", 'a'));
    try std.testing.expect(contains("abc", 'c'));
    try std.testing.expectEqual('c', last("abc"));
    try std.testing.expectEqual('7', digit(someDigit()));
    countOfNothing('a');
    countIsBounded("abca", 'a');
    try std.testing.expectEqual(1, same(one()) + zero());
}
