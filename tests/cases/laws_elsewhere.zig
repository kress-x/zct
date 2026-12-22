//! Laws about the functions of another file, which unfold where a claim
//! calls them, and ghost calls of a law of that file.
const std = @import("std");
const assert = std.debug.assert;
const lib = @import("lib/clamp.zig");

/// This file's `limit` is not the one that `clamp` reads.
const limit = 3;

//@ law
fn clampTwice(x: u8) void {
    assert(lib.clamp(lib.clamp(x)) == lib.clamp(x));
}

//@ law
fn limitIs(x: u8) void {
    assert(x > lib.limit);
    assert(lib.clamp(x) == 10 and limit == 3);
}

//@ law
fn swapTwice(p: lib.Point) void {
    const q = lib.swap(lib.swap(p));
    assert(q.x == p.x and q.y == p.y);
}

/// `half` needs a small argument, and the other file's law says it gets one.
//@ law
fn halfClamp(x: u8) void {
    //@ lib.clampSmall(x);
    assert(lib.half(lib.clamp(x)) <= 5);
}

//@ law
fn halfAny(x: u8) void {
    // expect: 37:12: error: cannot prove small(x) (precondition)
    assert(lib.half(x) <= 127);
}

//@ check
fn clampedHalf(x: u8) u8 {
    //@ lib.clampSmall(x);
    return lib.half(lib.clamp(x));
}

//@ check
fn unclampedHalf(x: u8) u8 {
    // expect: 49:12: error: cannot prove small(x) (precondition)
    return lib.half(x);
}

/// A condition that a spec function tests is a fact where it holds.
//@ check
fn testedHalf(x: u8) u8 {
    if (lib.small(x)) return lib.half(x);
    return if (x > 100) 1 else 2 + (if (lib.small(x)) lib.half(x) else 0);
}

test "the laws hold on samples" {
    for ([_]u8{ 0, 10, 11, 255 }) |x| {
        clampTwice(x);
        halfClamp(x);
        halfAny(x);
    }
    limitIs(11);
    swapTwice(.{ .x = 1, .y = 2 });
    try std.testing.expectEqual(5, clampedHalf(40));
    try std.testing.expectEqual(4, unclampedHalf(8));
    try std.testing.expectEqual(1, testedHalf(101));
}
