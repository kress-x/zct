//! Recursion: a function under `//@ decreases e` claims, at each call to
//! itself or to a function that calls it back, that `e` is at least 0 and
//! that the callee's measure on the arguments is less. A recursive function
//! without a measure is checked, but zct cannot prove it ends.
//@ check
const std = @import("std");

/// The measure goes down by one at each call.
//@ decreases n
fn countdown(n: u32) u32 {
    if (n == 0) return 0;
    return countdown(n - 1);
}

// expect: 23:12: error: cannot prove n < n (recursion measure)
// expect: 23:12: note: known facts: n >= 0, n <= 4294967295, n != 0
// expect: 23:12: note: the facts allow n = 1
// expect: 20:15: note: measure of 'stuck' declared here
/// Calls itself on the same value, so it never ends.
//@ decreases n
fn stuck(n: u32) u32 {
    if (n == 0) return 0;
    return stuck(n);
}

// expect: 34:12: error: cannot prove n >= 0 (recursion measure)
// expect: 34:12: note: known facts: n >= -2147483648, n <= 2147483647, n < 0, n + 1 <= 2147483647, n + 1 >= -2147483648
// expect: 34:12: note: the facts allow n = -1
// expect: 31:15: note: measure of 'rise' declared here
/// Counts up to 0 from below, so its measure is negative.
//@ decreases n
fn rise(n: i32) i32 {
    if (n >= 0) return n;
    return rise(n + 1);
}

/// The same with a measure that fits.
//@ decreases -n
fn riseFixed(n: i32) i32 {
    if (n >= 0) return n;
    return riseFixed(n + 1);
}

/// Two functions that call each other, each with a measure.
//@ decreases n
fn isEven(n: u32) bool {
    if (n == 0) return true;
    return isOdd(n - 1);
}

//@ decreases n
fn isOdd(n: u32) bool {
    if (n == 0) return false;
    return isEven(n - 1);
}

/// `pong` calls `ping` back but has no measure.
// expect: 62:12: error: cannot prove the recursion ends: 'pong' has no 'decreases'
//@ decreases n
fn ping(n: u32) u32 {
    if (n == 0) return 0;
    return pong(n - 1);
}

fn pong(n: u32) u32 {
    if (n == 0) return 0;
    return ping(n - 1);
}

// expect: 76:12: error: cannot prove the recursion ends: zct does not check 'helper'
/// A trusted function in the cycle is not checked, so neither is its
/// measure.
//@ decreases n
fn outer(n: u32) u32 {
    if (n == 0) return 0;
    return helper(n - 1);
}

//@ trusted
fn helper(n: u32) u32 {
    return outer(n);
}

/// Without a measure, recursion is checked for every other claim, and
/// the function is partial.
fn spin(n: u32) u32 {
    return spin(n);
}

/// A recursive call in a loop: the loop's condition keeps `i` below `n`.
//@ decreases n
fn sumBelow(n: u32) u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    //@ decreases n - i
    while (i < n) : (i += 1) {
        total +%= sumBelow(i);
    }
    return total;
}

// expect: 104:5: error: unsupported construct: a second 'decreases'
//@ decreases n
//@ decreases n + 1
fn twice(n: u32) u32 {
    if (n == 0) return 0;
    return twice(n - 1);
}

// expect: 111:15: error: unsupported construct: 'decreases' of a float
//@ decreases x
fn shrink(x: f64) f64 {
    return shrink(x);
}

// zct lists the trusted functions after the errors.
// expect: 80:1: note: 'helper' is trusted: zct does not check its body
