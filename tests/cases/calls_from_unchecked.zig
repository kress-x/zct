//! A call from code zct does not check to a checked function with a
//! precondition is a warning at the call, since nothing checks that the
//! precondition holds there; warnings alone leave the exit status 0. A call
//! in a `test` block is exempt, and so is one zct cannot name without type
//! inference.
const std = @import("std");
const assert = std.debug.assert;

//@ check
fn get(xs: []const u8, i: usize) u8 {
    assert(i < xs.len);
    return xs[i];
}

//@ check
fn half(x: u8) u8 {
    return x / 2;
}

fn unchecked(xs: []const u8, i: usize) u8 {
    // expect: 23:12: warning: call of 'get' from unchecked code: zct does not check its precondition here
    // A function without a precondition needs nothing of its caller.
    return get(xs, i) +% half(xs[0]);
}

//@ trusted
fn trusted(xs: []const u8) u8 {
    // expect: 29:12: warning: call of 'get' from unchecked code: zct does not check its precondition here
    return get(xs, 3);
}

const Box = struct {
    const Self = @This();
    /// A field is not in scope in a method: `get` below is the file's.
    get: u8,

    //@ check
    fn at(xs: []const u8, i: usize) u8 {
        assert(i < xs.len);
        return xs[i];
    }

    fn viaSelf(xs: []const u8) u8 {
        // expect: 46:16: warning: call of 'Self.at' from unchecked code: zct does not check its precondition here
        // expect: 46:34: warning: call of 'get' from unchecked code: zct does not check its precondition here
        return Self.at(xs, 0) +% get(xs, 1);
    }

    fn bare(xs: []const u8) u8 {
        // expect: 51:16: warning: call of 'at' from unchecked code: zct does not check its precondition here
        return at(xs, 0);
    }

    /// A nested container's members are not in scope outside it: `at` in
    /// `bare` is Box's.
    const Inner = struct {
        fn at(xs: []const u8) u8 {
            return xs[0];
        }
    };
};

fn viaType(xs: []const u8) u8 {
    // expect: 65:12: warning: call of 'Box.at' from unchecked code: zct does not check its precondition here
    return Box.at(xs, 1);
}

fn local(xs: []const u8) u8 {
    const S = struct {
        fn g(ys: []const u8) u8 {
            // expect: 72:20: warning: call of 'get' from unchecked code: zct does not check its precondition here
            return get(ys, 0);
        }
    };
    // `S` is a local, which zct does not look up.
    return S.g(xs);
}

/// A checked generic function that no checked code calls is unchecked.
//@ check
fn firstOf(x: anytype, xs: []const u8) u8 {
    _ = x;
    // expect: 84:12: warning: call of 'get' from unchecked code: zct does not check its precondition here
    return get(xs, 0);
}

/// One that checked code calls is checked, and so are its calls.
//@ check
fn lastOf(x: anytype, xs: []const u8) u8 {
    assert(xs.len > 0);
    _ = x;
    return get(xs, xs.len - 1);
}

//@ check
fn callsLast(xs: []const u8) u8 {
    assert(xs.len > 0);
    return lastOf(0, xs);
}

/// An alias of a function is not followed.
const fetch = get;

fn viaAlias(xs: []const u8) u8 {
    return fetch(xs, 0);
}

/// A method call needs the receiver's type, which zct does not infer.
const Pair = struct {
    const Self = @This();
    xs: []const u8,

    //@ check
    fn first(p: Pair) u8 {
        assert(p.xs.len > 0);
        return p.xs[0];
    }

    /// Each container's `Self` is its own.
    fn firstViaSelf(p: Pair) u8 {
        // expect: 122:16: warning: call of 'Self.first' from unchecked code: zct does not check its precondition here
        return Self.first(p);
    }
};

fn viaMethod(p: Pair) u8 {
    return p.first();
}

/// A function zct does not check has no precondition to warn about, even
/// one whose body starts with an assert.
fn loose(xs: []const u8) u8 {
    assert(xs.len > 2);
    return xs[2];
}

fn callsLoose(xs: []const u8) u8 {
    return loose(xs);
}

/// Code outside a function is evaluated at compile time.
const early = get("abc", 1);

test "calls in a test block are exempt" {
    const xs = "abcdefg";
    _ = get(xs, 5);
    const S = struct {
        fn g() u8 {
            return get("abcdefg", 6);
        }
    };
    _ = S.g();
    _ = unchecked(xs, 2);
    _ = trusted(xs);
    _ = Box.viaSelf(xs);
    _ = Box.bare(xs);
    _ = viaType(xs);
    _ = local(xs);
    _ = firstOf(0, xs);
    _ = callsLast(xs);
    _ = viaAlias(xs);
    _ = viaMethod(.{ .xs = xs });
    _ = Pair.firstViaSelf(.{ .xs = xs });
    _ = callsLoose(xs);
    _ = early;
}

// expect: zct: 6 functions checked, 0 laws proven, 1 trusted, 0 unchecked calls, 9 calls from unchecked code, 0 ownership gaps
