//! Loops: each `while` and `for` is a local recursive function whose
//! precondition is the loop's invariant. zct proves the invariant on entry
//! and after each iteration, and a `decreases` measure at each iteration's
//! end; a variable the loop changes keeps only the facts its invariant
//! states. Provisional name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The design's example: the invariant bounds the total, so it fits. The
/// bound is `std.math.maxInt(u32) / 255` until the standard library table.
//@ ensures |r| r <= xs.len * 255
fn sum(xs: []const u8) u32 {
    assert(xs.len <= 16843009);
    var total: u32 = 0;
    //@ invariant |n| total <= n * 255
    for (xs) |x| {
        total += x;
    }
    return total;
}

/// A zero leaves `left` as it is, so the count no longer adds up.
fn remaining(xs: []const u8) usize {
    // expect: 30:23: error: cannot prove left + n == xs.len (loop invariant)
    // expect: 33:5: note: after an iteration that ends here
    // expect: 30:23: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, left >= 0, left <= 18446744073709551615, n >= 0, n <= xs.len, left + n == xs.len, n < xs.len
    // expect: 30:23: note: the facts allow xs.len = 1, left = 1, n = 0
    var left: usize = xs.len;
    //@ invariant |n| left + n == xs.len
    for (xs) |x| {
        if (x != 0) left -= 1;
    }
    return left;
}

/// The same mistake through `continue`.
fn skipZeros(xs: []const u8) usize {
    // expect: 44:23: error: cannot prove left + n == xs.len (loop invariant)
    // expect: 46:21: note: after an iteration that continues here
    // expect: 44:23: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, left >= 0, left <= 18446744073709551615, n >= 0, n <= xs.len, left + n == xs.len, n < xs.len
    // expect: 44:23: note: the facts allow xs.len = 1, left = 1, n = 0
    var left: usize = xs.len;
    //@ invariant |n| left + n == xs.len
    for (xs) |x| {
        if (x == 0) continue;
        left -= 1;
    }
    return left;
}

/// `lo = mid` keeps the range as it is when it holds one item.
fn search(xs: []const u8, v: u8) bool {
    // expect: 61:19: error: cannot prove hi - lo decreases (loop measure)
    // expect: 70:5: note: after an iteration that ends here
    // expect: 61:19: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, lo >= 0, lo <= 18446744073709551615, hi >= 0, hi <= 18446744073709551615, lo <= hi, hi <= xs.len, lo < hi, hi - lo >= 0, (hi - lo) / 2 >= 0, (hi - lo) / 2 <= hi - lo, (hi - lo) / 2 * 2 <= hi - lo, hi - lo < (hi - lo) / 2 * 2 + 2, lo + (hi - lo) / 2 <= 18446744073709551615
    // expect: 61:19: note: the facts allow hi = 1, lo = 0, (hi - lo) / 2 = 0, xs.len = 1
    var lo: usize = 0;
    var hi: usize = xs.len;
    //@ invariant lo <= hi and hi <= xs.len
    //@ decreases hi - lo
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (xs[mid] == v) return true;
        if (xs[mid] < v) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    return false;
}

/// `lo = mid + 1` always shrinks the range.
fn searchFixed(xs: []const u8, v: u8) bool {
    var lo: usize = 0;
    var hi: usize = xs.len;
    //@ invariant lo <= hi and hi <= xs.len
    //@ decreases hi - lo
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (xs[mid] == v) return true;
        if (xs[mid] < v) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return false;
}

/// One step too far: `i == xs.len` reads past the end.
fn overrun(xs: []const u8) u8 {
    // expect: 102:17: error: cannot prove i < xs.len (index out of bounds)
    // expect: 102:17: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, xs.len < 1000, i >= 0, i <= 18446744073709551615, i <= xs.len
    // expect: 102:17: note: the facts allow xs.len = 0, i = 0
    // expect: 102:17: note: to fix: test 'if (i < xs.len)' first, assert it at the start of the function, or state a loop invariant
    assert(xs.len < 1000);
    var s: u8 = 0;
    var i: usize = 0;
    while (i <= xs.len) : (i += 1) {
        s +%= xs[i];
    }
    return s;
}

/// `x` is never more than 1, but the loop changes it and no invariant says
/// so: zct knows only its range, and reports values the program never has.
fn flag(xs: []const u8) u8 {
    // expect: 118:14: error: cannot prove x + 1 <= 255 (u8 overflow)
    // expect: 118:14: note: known facts: x >= 0, x <= 255
    // expect: 118:14: note: the facts allow x = 255
    // expect: 118:14: note: to fix: assert a bound at the start of the function, state a loop invariant, or use '+%'
    var x: u8 = 0;
    for (xs) |_| {
        x = 1;
    }
    return x + 1;
}

/// The index of the first zero, or `xs.len`.
//@ ensures |r| r <= xs.len
fn firstZero(xs: []const u8) usize {
    var i: usize = 0;
    //@ invariant i <= xs.len
    while (i < xs.len) : (i += 1) {
        if (xs[i] == 0) break;
    }
    return i;
}

/// Counts the items that are not zero.
//@ ensures |r| r <= xs.len
fn nonZero(xs: []const u8) usize {
    var r: usize = 0;
    //@ invariant |n| r <= n
    for (xs) |x| {
        if (x == 0) continue;
        r += 1;
    }
    return r;
}

/// Whether `xs` and `ys` share an item.
fn share(xs: []const u8, ys: []const u8) bool {
    var found: bool = false;
    outer: for (xs) |x| {
        for (ys) |y| {
            if (x == y) {
                found = true;
                break :outer;
            }
        }
    }
    return found;
}

/// The loop runs until it returns.
fn firstAbove(xs: []const u8, v: u8) usize {
    var i: usize = 0;
    //@ invariant i <= xs.len
    while (true) {
        if (i == xs.len) return xs.len;
        if (xs[i] > v) return i;
        i += 1;
    }
}

/// Inputs of a `for` loop must have equal lengths.
fn matches(xs: []const u8, ys: []const u8) usize {
    // expect: 176:14: error: cannot prove ys.len == xs.len (unequal lengths)
    // expect: 176:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, ys.len >= 0, ys.len <= 18446744073709551615
    // expect: 176:14: note: the facts allow xs.len = 0, ys.len = 1
    var r: usize = 0;
    //@ invariant |n| r <= n
    for (xs, ys) |x, y| {
        if (x == y) r += 1;
    }
    return r;
}

/// The same, with the lengths checked first.
//@ ensures |r| r <= xs.len
fn matchesChecked(xs: []const u8, ys: []const u8) usize {
    assert(xs.len == ys.len);
    var r: usize = 0;
    //@ invariant |n| r <= n
    for (xs, ys) |x, y| {
        if (x == y) r += 1;
    }
    return r;
}

/// The index capture is in bounds.
fn sameAsIndex(xs: []const u8) usize {
    var r: usize = 0;
    //@ invariant |n| r <= n
    for (xs, 0..) |_, i| {
        if (xs[i] == 0) r += 1;
    }
    return r;
}

/// A range counts from its start.
//@ ensures |r| r <= 81
fn digitSum() usize {
    var r: usize = 0;
    //@ invariant |n| r <= n * 9
    for (1..10) |k| {
        r += k;
    }
    return r;
}

/// Ghost code cannot leave a loop.
fn ghostBreak(xs: []const u8) usize {
    // expect: 221:25: error: ghost code cannot break
    var i: usize = 0;
    //@ invariant i <= xs.len
    while (i < xs.len) : (i += 1) {
        //@ if (i == 3) break;
    }
    return i;
}

/// `else` runs when the loop ends without `break`.
//@ ensures |r| r <= xs.len
fn indexOf(xs: []const u8, v: u8) usize {
    var i: usize = 0;
    //@ invariant i <= xs.len
    while (i < xs.len) : (i += 1) {
        if (xs[i] == v) break;
    } else {
        return xs.len;
    }
    return i;
}

/// The same for a `for` loop.
fn hasZero(xs: []const u8) bool {
    for (xs) |x| {
        if (x == 0) break;
    } else return false;
    return true;
}

/// A counter that no capture or invariant names is `n` in the notes, or
/// `n2` and on when the function uses `n`, as an outer loop's counter or a
/// local does.
fn nestedCounters(xs: []const u8, ys: []const u8) u8 {
    for (xs) |x| {
        for (ys) |y| {
            // expect: 257:19: error: cannot prove x + y <= 255 (u8 overflow)
            // expect: 257:19: note: known facts: xs[n] >= 0, xs[n] <= 255, ys[n2] >= 0, ys[n2] <= 255
            // expect: 257:19: note: the facts allow xs[n] = 255, ys[n2] = 1
            // expect: 257:19: note: to fix: assert a bound at the start of the function, state a loop invariant, or use '+%'
            if (x + y > 9) return 1;
        }
    }
    return 0;
}

fn counterBesideLocal(xs: []const u8, i: usize) usize {
    assert(i <= xs.len);
    var n: usize = 0;
    for (i..xs.len) |k| {
        // expect: 271:11: error: cannot prove n + xs[k] <= 18446744073709551615 (usize overflow)
        // expect: 271:11: note: known facts: n >= 0, n <= 18446744073709551615, xs[i + n2] >= 0, xs[i + n2] <= 255
        // expect: 271:11: note: the facts allow n = 18446744073709551615, xs[i + n2] = 1
        // expect: 271:11: note: to fix: assert a bound at the start of the function, state a loop invariant, or use '+%='
        n += xs[k];
    }
    return n;
}
