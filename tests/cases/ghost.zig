//! Ghost code: `//@` lines that zct checks and the compiled program never
//! runs. A ghost assert is a claim to prove and a fact after it, a ghost
//! `const`, `if` or `switch` works as in real code, and ghost code may read
//! real variables but not change them. Provisional name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// A ghost assert after other code is a claim, proved here from the
/// precondition.
fn below(xs: []const u8, i: usize, j: usize) u8 {
    assert(i < j);
    assert(j <= xs.len);
    const k = i;
    //@ assert(k < xs.len);
    return xs[k];
}

/// A ghost assert zct cannot prove is reported, and is a fact after it, so
/// the indexing it guards is not reported again.
fn unproved(xs: []const u8, i: usize) u8 {
    const k = i;
    // expect: 24:9: error: cannot prove k < xs.len (assert)
    //@ assert(k < xs.len);
    return xs[k];
}

/// A ghost `const` names a value for the ghost code after it.
fn lastByte(xs: []const u8) u8 {
    assert(xs.len > 0);
    const n = xs.len - 1;
    //@ const m = xs.len;
    //@ assert(n < m);
    return xs[n];
}

/// A ghost `if` proves each assert on the path where it runs.
fn digit(x: u8) u8 {
    assert(x < 10);
    const d = '0' + x;
    //@ if (x < 5) {
    //@     assert(d < '5');
    //@ } else {
    //@     assert(d >= '5');
    //@ }
    return d;
}

/// A ghost `if` whose assert does not hold on its path.
fn wrongBranch(x: u8) u8 {
    const y = x;
    // expect: 54:13: error: cannot prove y > 4 (assert)
    //@ if (y > 3) {
    //@     assert(y > 4);
    //@ }
    return y;
}

/// A ghost `switch` without `else` must cover every value, which the
/// precondition makes three here.
fn small(x: u8) u8 {
    assert(x < 3);
    const y = x;
    //@ switch (y) {
    //@     0 => assert(y == 0),
    //@     1, 2 => assert(y > 0),
    //@ }
    return y;
}

/// A ghost `unreachable` claims that its path cannot run, here in a ghost
/// block.
fn capped(x: u8) u8 {
    assert(x < 3);
    const y = x;
    //@ {
    //@     if (y > 5) unreachable;
    //@ }
    return y;
}

/// Zig does not check that a ghost `switch` covers every value, so zct
/// does.
fn missing(x: u8) u8 {
    assert(x < 4);
    const y = x;
    // expect: 88:9: error: cannot prove a prong matches y (switch)
    //@ switch (y) {
    //@     0 => assert(y == 0),
    //@     1, 2 => assert(y > 0),
    //@ }
    return y;
}

/// Ghost code cannot change the program, so it cannot assign a real
/// variable.
fn assignsReal(x: u8) u8 {
    var y = x;
    // expect: 100:9: error: ghost code cannot assign the real variable 'y'
    //@ y = 0;
    y +%= 1;
    return y;
}

/// Nor write to memory.
fn writesMemory(xs: []u8) void {
    assert(xs.len > 0);
    const n = xs.len;
    // expect: 110:9: error: ghost code cannot assign 'xs[0]'
    //@ xs[0] = 1;
    _ = n;
}

/// Nor return.
fn returns(x: u8) u8 {
    const y = x;
    // expect: 118:9: error: ghost code cannot return
    //@ return 0;
    return y;
}

test "the checked functions run as plain Zig" {
    var xs = [_]u8{ 1, 2, 3 };
    try std.testing.expectEqual(2, below(&xs, 1, 2));
    try std.testing.expectEqual(3, unproved(&xs, 2));
    try std.testing.expectEqual(3, lastByte(&xs));
    try std.testing.expectEqual('7', digit(7));
    try std.testing.expectEqual(4, wrongBranch(4));
    try std.testing.expectEqual(2, small(2));
    try std.testing.expectEqual(1, capped(1));
    try std.testing.expectEqual(3, missing(3));
    try std.testing.expectEqual(6, assignsReal(5));
    writesMemory(&xs);
    try std.testing.expectEqual(9, returns(9));
}

/// An `if` may give a value in ghost code too.
fn chosen(x: u8) u8 {
    // expect: 142:9: error: cannot prove (if (y > 3) @as(u8, 1) else 2) <= 2 (assert)
    // expect: 143:9: error: cannot prove (if (y > 3) @as(u8, 1) else 2) < 2 (assert)
    const y = x;
    //@ assert((if (y > 3) @as(u8, 1) else 2) <= 2);
    //@ assert((if (y > 3) @as(u8, 1) else 2) < 2);
    return y;
}

test chosen {
    try std.testing.expectEqual(4, chosen(4));
}
