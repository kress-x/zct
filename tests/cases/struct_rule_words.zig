//! Where a rule may stand, and what one may say.
//@ check
const std = @import("std");

const max = 8;
var limit: u8 = 8;

// A rule may name constants, and calls that zct evaluates.
//@ invariant |s| s.n < max and s.n != std.math.maxInt(u8)
//@ invariant |s| 2 * s.n <= s.m
pub const Fine = packed struct {
    n: u8,
    m: u16,
};

fn half(x: Fine) u16 {
    std.debug.assert(x.n < 8 and x.m >= x.n);
    return x.m - x.n;
}

// expect: 22:25: error: unsupported construct: 'limit' in a contract
//@ invariant |s| s.n < limit
const AVar = struct { n: u8 };

// expect: 26:19: error: unsupported construct: 's.p.*' in a contract
//@ invariant |s| s.p.* < 3
const Behind = struct { p: *u8 };

// expect: 30:19: error: unsupported construct: 's.xs[0]' in a contract
//@ invariant |s| s.xs[0] < 3
const Element = struct { xs: []u8 };

// expect: 34:19: error: unsupported construct: 's.m' in a contract
//@ invariant |s| s.m < 3
const NoField = struct { n: u8 };

// expect: 38:19: error: unsupported construct: 'small(s.n)' in a contract
//@ invariant |s| small(s.n)
const ACall = struct { n: u8 };

// expect: 42:5: error: the rule of a struct needs a name for the value, as in '//@ invariant |s| s.len <= s.buf.len'
//@ invariant n < 3
const NoCapture = struct { n: u8 };

// expect: 46:5: error: zct reads no rule there: only a struct can have a rule
//@ invariant |s| s.n < 3
const AnEnum = enum { n };

// expect: 50:5: error: zct reads no rule there: only a struct can have a rule
//@ invariant |s| s.n < 3
const AUnion = union(enum) { n: u8 };

fn Generic(comptime T: type) type {
    // expect: 55:9: error: zct reads no rule there: only a struct that a 'const' names can have a rule
    //@ invariant |s| s.n < 3
    return struct { n: T };
}

fn inside() void {
    // expect: 61:9: error: zct reads no rule there: the struct is declared in a function
    //@ invariant |s| s.n < 3
    const Inside = struct { n: u8 };
    // expect: 64:9: error: unsupported construct: name 'Inside'
    _ = Inside;
}

fn small(x: u8) bool {
    return x < 3;
}

// expect: 72:5: error: 'invariant' must come before a loop or a struct
//@ invariant |s| s.n < 3
const none = 3;
