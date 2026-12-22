//! `assert` is Zig's by any name a `const` at the top of the file gives it,
//! and only then: a function that is merely called `assert` promises
//! nothing.
//@ check
const lib = @import("std");
const debug = @import("std").debug;
const require = @import("std").debug.assert;

const own = struct {
    fn assert(ok: bool) void {
        if (!ok) return;
    }
};

fn next(x: u8) u8 {
    require(x < 9);
    return x + 1;
}

fn nextToo(x: u8) u8 {
    debug.assert(x < 9);
    return x + 1;
}

fn nextAgain(x: u8) u8 {
    lib.debug.assert(x < 9);
    return x + 1;
}

fn nextWrong(x: u8) u8 {
    // expect: 33:14: error: cannot prove x + 1 <= 255 (u8 overflow)
    own.assert(x < 9);
    return x + 1;
}

fn caller() u8 {
    // expect: 38:12: error: cannot prove 9 < 9 (precondition)
    return next(9) +% nextAgain(8);
}

fn callerToo() u8 {
    // expect: 43:12: error: cannot prove 10 < 9 (precondition)
    return nextToo(10);
}

test "the checked functions run as plain Zig" {
    try lib.testing.expectEqual(2, next(1));
    try lib.testing.expectEqual(2, nextToo(1));
    try lib.testing.expectEqual(2, nextAgain(1));
    try lib.testing.expectEqual(2, nextWrong(1));
    _ = &caller;
}

/// Other functions of `std.debug` promise nothing.
fn readable(xs: []const u8) u8 {
    // expect: 58:14: error: cannot prove 0 < xs.len (index out of bounds)
    lib.debug.assertReadable(xs);
    return xs[0];
}

test readable {
    try lib.testing.expectEqual(3, readable(&.{3}));
}
