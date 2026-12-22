//! Optionals and error unions: `opt.?` claims that `opt` is not null, and
//! an `if` test, a capture or `orelse` proves it. An `E!T` function's
//! `ensures` holds of the success value at each return, and callers get it
//! after `try` or `catch`. `catch unreachable` claims that the call never
//! fails.
//! Provisional name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// An unwrap that nothing tested.
fn unchecked(x: ?usize) usize {
    // expect: 16:13: error: cannot prove x != null (null unwrap)
    // expect: 16:13: note: no known facts share a variable with the claim
    // expect: 16:13: note: to fix: test 'if (x != null)' first, or use 'orelse'
    return x.?;
}

/// The `if` test proves the unwrap.
fn tested(x: ?usize) usize {
    if (x != null) return x.?;
    return 0;
}

/// So does an early return on null.
fn early(x: ?usize) usize {
    if (x == null) return 0;
    return x.?;
}

/// A capture is the payload, with its type's range as its only facts.
fn captured(xs: []const u8, i: ?usize) u8 {
    if (i) |j| {
        if (j < xs.len) return xs[j];
    }
    return 0;
}

/// So the capture alone does not prove an index in bounds.
fn capturedUnchecked(xs: []const u8, i: ?usize) u8 {
    // expect: 45:25: error: cannot prove j < xs.len (index out of bounds)
    // expect: 45:25: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, j >= 0, j <= 18446744073709551615
    // expect: 45:25: note: the facts allow xs.len = 0, j = 0
    // expect: 45:25: note: to fix: test 'if (j < xs.len)' first, or assert it at the start of the function
    if (i) |j| return xs[j];
    return 0;
}

/// `orelse return` gives the payload for the rest of the function.
fn orElse(xs: []const u8, i: ?usize) u8 {
    const j = i orelse return 0;
    if (j < xs.len) return xs[j];
    return 0;
}

const Error = error{TooBig};

/// An error return claims nothing, a success return claims `ensures`.
//@ ensures |r| r < 10
fn small(x: u32) Error!u32 {
    if (x >= 10) return error.TooBig;
    return x;
}

/// Breaks the postcondition when `x` is 10.
//@ ensures |r| r < 10
fn wrong(x: u32) Error!u32 {
    if (x > 10) return error.TooBig;
    // expect: 72:5: error: cannot prove x < 10 (postcondition)
    // expect: 72:5: note: known facts: x >= 0, x <= 4294967295, x <= 10
    // expect: 72:5: note: the facts allow x = 10
    return x;
}

/// After `try`, `small`'s postcondition proves the index in bounds.
fn useTry(xs: []const u8, x: u32) Error!u8 {
    assert(xs.len == 10);
    const i = try small(x);
    return xs[i];
}

/// So does `catch return`.
fn useCatch(xs: []const u8, x: u32) u8 {
    assert(xs.len == 10);
    const i = small(x) catch return 0;
    return xs[i];
}

/// The notes show what `small` promised when it is not enough.
fn tooShort(xs: []const u8, x: u32) Error!u8 {
    assert(xs.len == 9);
    const i = try small(x);
    // expect: 97:14: error: cannot prove i < xs.len (index out of bounds)
    // expect: 97:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, xs.len == 9, i >= 0, i <= 4294967295, i < 10
    // expect: 97:14: note: the facts allow xs.len = 9, i = 9
    // expect: 97:14: note: to fix: test 'if (i < xs.len)' first, or assert it at the start of the function
    return xs[i];
}

/// The postcondition passes through `return try`.
//@ ensures |r| r < 10
fn passOn(x: u32) Error!u32 {
    return try small(x);
}

/// And through returning the error union itself.
//@ ensures |r| r < 10
fn passOnDirect(x: u32) Error!u32 {
    return small(x);
}

/// zct does not know when `small` fails, so it cannot prove this.
fn neverFails(x: u32) u32 {
    // expect: 116:27: error: cannot prove small(x) is not an error (unreachable)
    // expect: 116:27: note: known facts: x >= 0, x <= 4294967295
    return small(x) catch unreachable;
}
