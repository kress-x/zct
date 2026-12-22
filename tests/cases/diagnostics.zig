//! Diagnostics: an unproven claim is an error that states it, then notes
//! with the facts zct knew about it, values that break it, where a broken
//! precondition was declared, and the usual fix. An unsupported call names
//! the way around it.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The values in the note do overflow: 4294967295 + 1 does not fit.
fn average(a: u32, b: u32) u32 {
    // expect: 15:15: error: cannot prove a + b <= 4294967295 (u32 overflow)
    // expect: 15:15: note: known facts: a >= 0, a <= 4294967295, b >= 0, b <= 4294967295
    // expect: 15:15: note: the facts allow a = 4294967295, b = 1
    // expect: 15:15: note: to fix: assert a bound at the start of the function, or use '+%'
    return (a + b) / 2;
}

/// The precondition note points at the leading assert.
fn get(xs: []const u8, i: usize) u8 {
    assert(i < xs.len);
    return xs[i];
}

fn first(xs: []const u8, i: usize) u8 {
    // expect: 29:12: error: cannot prove i < xs.len (precondition)
    // expect: 29:12: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615
    // expect: 29:12: note: the facts allow xs.len = 0, i = 0
    // expect: 20:5: note: precondition of 'get' declared here
    return get(xs, i);
}

fn ratio(a: u32, b: u32) u32 {
    // expect: 37:14: error: cannot prove b != 0 (division by zero)
    // expect: 37:14: note: known facts: b >= 0, b <= 4294967295
    // expect: 37:14: note: the facts allow b = 0
    // expect: 37:14: note: to fix: test 'if (b != 0)' first, or assert it at the start of the function
    return a / b;
}

fn at(xs: []const u8, i: usize) u8 {
    // expect: 45:14: error: cannot prove i < xs.len (index out of bounds)
    // expect: 45:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615
    // expect: 45:14: note: the facts allow xs.len = 0, i = 0
    // expect: 45:14: note: to fix: test 'if (i < xs.len)' first, or assert it at the start of the function
    return xs[i];
}

fn doubled(x: u8) u8 {
    // expect: 51:12: error: unsupported construct: call of 'scaled', whose return type 'if (wide) u16 else u8' needs comptime evaluation
    // expect: 51:12: note: to call it from checked code, wrap it in a '//@ trusted' function with a contract
    return scaled(false, x);
}

//@ trusted
fn scaled(comptime wide: bool, x: u8) if (wide) u16 else u8 {
    return x *% 2;
}

/// A call bound to a `const` goes by that name in the facts.
fn sumTwo(xs: []const u8) u8 {
    // expect: 68:14: error: cannot prove a + b <= 255 (u8 overflow)
    // expect: 68:14: note: known facts: a >= 0, a <= 255, b >= 0, b <= 255
    // expect: 68:14: note: the facts allow a = 255, b = 1
    // expect: 68:14: note: to fix: assert a bound at the start of the function, or use '+%'
    assert(xs.len > 1);
    const a = get(xs, 0);
    const b = get(xs, 1);
    return a + b;
}

/// A later assert is a claim: its notes give the facts known before it and
/// values that break it.
fn ordered(x: u8, y: u8) void {
    // expect: 79:5: error: cannot prove x < y (assert)
    // expect: 79:5: note: known facts: x >= 0, x <= 255, y >= 0, y <= 255, x > 0, y != 0
    // expect: 79:5: note: the facts allow y = 1, x = 1
    assert(x > 0);
    if (y == 0) return;
    assert(x < y);
}

test "each function runs on values that do not trap" {
    const xs = [_]u8{ 1, 2, 0 };
    _ = average(1, 2);
    _ = first(&xs, 0);
    _ = ratio(4, 2);
    _ = at(&xs, 1);
    _ = doubled(2);
    _ = sumTwo(&xs);
    ordered(1, 2);
}

//@ ensures |r| x <= 5 and r <= x
fn upToFive(x: u8) u8 {
    assert(x <= 5);
    return x / 2;
}

/// A fact about literals alone says nothing.
fn literalFact() u8 {
    // expect: 106:14: error: cannot prove y - 1 >= 0 (u8 overflow)
    // expect: 106:14: note: known facts: y >= 0, y <= 255, y <= 5
    // expect: 106:14: note: the facts allow y = 0
    // expect: 106:14: note: to fix: assert a bound at the start of the function, or use '-%'
    const y = upToFive(5);
    return y - 1;
}

fn change(p: *u8) void {
    p.* = 2;
}

/// Nor does one that two older reads of a place are equal.
fn olderReads(p: *u8) void {
    // expect: 123:5: error: cannot prove p.* == b (assert)
    // expect: 123:5: note: known facts: p.* (earlier) >= 0, p.* (earlier) <= 255
    // expect: 123:5: note: the facts allow p.* = 1, p.* (earlier) = 0
    const a = p.*;
    change(p);
    const b = p.*;
    if (a != b) return;
    change(p);
    assert(p.* == b);
}

test literalFact {
    var x: u8 = 2;
    olderReads(&x);
    try std.testing.expectEqual(1, literalFact());
}

// expect: 55:1: note: 'scaled' is trusted: zct does not check its body
