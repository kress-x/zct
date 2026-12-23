//! The `ensures` of a function that returns an error union or an optional,
//! where it calls a function: callers know it of what the result holds. One
//! without a capture holds of a `null` too, and never of an error.
//@ check
const std = @import("std");
const assert = std.debug.assert;

//@ spec
fn small(x: u32) bool {
    return x < 5;
}

//@ ensures |r| small(r)
fn orError(x: u32) !u32 {
    if (x >= 5) return error.Big;
    return x;
}

//@ ensures |r| small(r)
fn orNull(x: u32) ?u32 {
    return if (x < 5) x else null;
}

fn tried(x: u32) !void {
    // expect: 29:5: error: cannot prove r < 4 (assert)
    const r = try orError(x);
    assert(small(r));
    assert(r < 5);
    assert(r < 4);
}

fn caught(x: u32) void {
    const r = orError(x) catch 0;
    assert(small(r));
}

fn caughtLarge(x: u32) void {
    // expect: 40:5: error: cannot prove small(r) (assert)
    const r = orError(x) catch 6;
    assert(small(r));
}

fn captured(x: u32) void {
    // expect: 45:51: error: cannot prove small(x) (assert)
    if (orError(x)) |r| assert(small(r)) else |_| assert(small(x));
}

fn unwrapped(x: u32) void {
    // expect: 50:46: error: cannot prove small(x) (assert)
    if (orNull(x)) |r| assert(small(r)) else assert(small(x));
}

fn defaulted(x: u32) void {
    const r = orNull(x) orelse 0;
    assert(small(r));
}

//@ ensures small(limit)
fn below(x: u32, limit: u32) ?u32 {
    // expect: 61:24: error: cannot prove this path is impossible (unreachable)
    if (!small(limit)) unreachable;
    if (x >= limit) return null;
    return x;
}

//@ ensures small(limit)
fn belowUnsure(x: u32, limit: u32) ?u32 {
    // expect: 70:21: error: cannot prove small(limit) (postcondition)
    // expect: 71:5: error: cannot prove small(limit) (assert)
    if (x >= limit) return null;
    assert(small(limit));
    return x;
}

//@ ensures limit > 0
fn stated(x: u32, limit: u32) ?u32 {
    // expect: 79:5: error: cannot prove limit > 0 (postcondition)
    if (x < limit) return x;
    return null;
}

test "the calls run" {
    try tried(3);
    caught(9);
    captured(1);
    unwrapped(1);
    defaulted(9);
    caughtLarge(1);
    _ = below(1, 4);
    _ = belowUnsure(1, 4);
    _ = stated(1, 4);
}
