//! Method calls, `x.f(...)`, `T.f(...)` and `a.b.f(...)`, on the
//! containers of this file and of another: Zig passes `x` as it is, as `&x`
//! or as `x.*`, whichever `f`'s first parameter takes, and zct checks `f`'s
//! contract at the call. A call that may write through its receiver makes
//! zct forget what it knew about it.
//@ check
const std = @import("std");
const assert = std.debug.assert;
const geometry = @import("lib/geometry.zig");

const Counter = struct {
    n: u8,
    limit: u8 = 200,

    //@ ensures |r| r <= cap
    fn capped(cap: u8, n: u8) u8 {
        return @min(cap, n);
    }

    fn init(n: u8) Counter {
        return .{ .n = n };
    }

    fn get(self: Counter) u8 {
        return self.n;
    }

    fn peek(self: *const Counter) u8 {
        return self.n;
    }

    /// The contract of a method.
    //@ ensures |r| r > by
    fn above(self: Counter, by: u8) u8 {
        assert(by < 100);
        return @max(self.n, by + 1);
    }

    fn bump(self: *Counter) void {
        self.n +%= 1;
    }

    fn bumpTwice(self: *Counter) void {
        self.bump();
        Counter.bump(self);
    }
};

fn below(c: Counter, by: u8) u8 {
    // expect: 56:12: error: cannot prove by < 100 (precondition)
    // expect: 56:12: note: known facts: by >= 0, by <= 255
    // expect: 56:12: note: the facts allow by = 100
    // expect: 35:9: note: precondition of 'above' declared here
    const r = c.above(50);
    assert(r > 50);
    return c.above(by);
}

/// A function of a container is called by its name too.
fn named(c: Counter) u8 {
    assert(Counter.capped(10, c.n) <= 10);
    const d: Counter = .init(3);
    return Counter.get(d) / 2;
}

/// `bump` takes `&c`, so `c.n` may be anything after it, ...
fn bumped() void {
    // expect: 74:5: error: cannot prove c.n == 1 (assert)
    // expect: 74:5: note: no known facts share a variable with the claim
    // expect: 74:5: note: the facts allow c.n = 0
    var c: Counter = .{ .n = 1 };
    assert(c.n == 1);
    c.bump();
    assert(c.n == 1);
}

/// ... but `get` and `peek` cannot change `c`.
fn unchanged() void {
    var c: Counter = .{ .n = 1 };
    _ = c.get();
    _ = c.peek();
    assert(c.n == 1);
    c.bump();
}

const Pair = struct { a: Counter, b: Counter, n: u8 };

/// The receiver may be a field of a local, ...
fn field() void {
    // expect: 96:5: error: cannot prove p.a.n == 1 (assert)
    // expect: 96:5: note: no known facts share a variable with the claim
    // expect: 96:5: note: the facts allow p.a.n = 0
    var p: Pair = .{ .a = .{ .n = 1 }, .b = .{ .n = 2 }, .n = 3 };
    assert(p.a.n == 1);
    p.a.bump();
    assert(p.a.n == 1);
}

/// ... or what a pointer or a slice points at, ...
fn behind(p: *Pair, cs: []Counter, i: usize) u8 {
    // expect: 110:5: error: cannot prove p.a.n == before (assert)
    // expect: 110:5: note: known facts: p.*.a.n (earlier) >= 0, p.*.a.n (earlier) <= 255
    // expect: 110:5: note: the facts allow p.*.a.n = 1, p.*.a.n (earlier) = 0
    // expect: 111:7: error: cannot prove i < cs.len (index out of bounds)
    // expect: 111:7: note: known facts: cs.len >= 0, cs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615
    // expect: 111:7: note: the facts allow cs.len = 0, i = 0
    // expect: 111:7: note: to fix: test 'if (i < cs.len)' first, or assert it at the start of the function
    const before = p.a.n;
    p.a.bump();
    assert(p.a.n == before);
    cs[i].bump();
    return p.b.get();
}

/// ... or what a call gives.
fn chained(p: *const Pair) u8 {
    return Counter.init(p.n).above(7);
}

/// A write through one pointer may be to what another points at, ...
fn aliased(p: *Counter, q: *Counter) void {
    // expect: 128:5: error: cannot prove p.n == n (assert)
    // expect: 128:5: note: known facts: p.*.n (earlier) >= 0, p.*.n (earlier) <= 255
    // expect: 128:5: note: the facts allow p.*.n = 1, p.*.n (earlier) = 0
    const before = p.peek();
    const n = p.n;
    q.bump();
    assert(p.n == n);
    _ = before;
}

/// ... and a loop that calls such a method starts from anything.
fn looped(n: u8) void {
    // expect: 139:5: error: cannot prove c.n == 0 (assert)
    // expect: 139:5: note: no known facts share a variable with the claim
    // expect: 139:5: note: the facts allow c.n = 1
    var c: Counter = .{ .n = 0 };
    for (0..n) |_| c.bump();
    assert(c.n == 0);
}

/// A loop that only reads keeps what it knew.
fn loopedReads(n: u8) void {
    var c: Counter = .{ .n = 0 };
    for (0..n) |_| _ = c.get();
    assert(c.n == 0);
    c.bump();
}

/// A name that the loop declares is another variable than an earlier one
/// of the same name.
fn renamed(n: u8, p: *Counter) void {
    // expect: 165:5: error: cannot prove p.n == before (assert)
    // expect: 165:5: note: known facts: p.*.n (earlier) >= 0, p.*.n (earlier) <= 255
    // expect: 165:5: note: the facts allow p.*.n = 1, p.*.n (earlier) = 0
    {
        const c: Counter = .{ .n = 0 };
        _ = c.get();
    }
    const before = p.n;
    for (0..n) |_| {
        const c = p;
        c.bump();
    }
    assert(p.n == before);
}

/// An arm of an `if` may change what the receiver holds.
fn inArm(yes: bool) u8 {
    // expect: 175:5: error: cannot prove c.n == 1 (assert)
    // expect: 175:5: note: no known facts share a variable with the claim
    // expect: 175:5: note: the facts allow c.n = 0
    var c: Counter = .{ .n = 1 };
    const r = if (yes) next(&c) else 0;
    assert(c.n == 1);
    return r;
}

fn next(c: *Counter) u8 {
    c.bump();
    return c.n;
}

const Color = enum {
    red,
    green,

    const other = opposite;

    fn opposite(c: Color) Color {
        return switch (c) {
            .red => .green,
            .green => .red,
        };
    }

    fn index(c: Color) u8 {
        return switch (c) {
            .red => 0,
            .green => 1,
        };
    }
};

/// Enums have methods too, and a method may go by another name.
fn colors(c: Color) u8 {
    // expect: 211:41: error: cannot prove c.other().opposite().index() + 255 <= 255 (u8 overflow)
    // expect: 211:41: note: known facts: c.opposite().opposite().index() >= 0, c.opposite().opposite().index() <= 255
    // expect: 211:41: note: the facts allow c.opposite().opposite().index() = 1
    // expect: 211:41: note: to fix: assert a bound at the start of the function, or use '+%'
    return c.other().opposite().index() + 255;
}

/// The containers of another file have theirs.
fn elsewhere(p: geometry.Point, s: *geometry.Shape) u16 {
    const r = p.halved(4);
    assert(r <= 4);
    s.reset();
    return geometry.Point.origin().halved(0);
}

/// So does what a generic function of another file returns, whose instances
/// zct does not check: the call has its precondition but is unchecked.
fn generic(xs: geometry.List(u8)) u8 {
    return xs.at(0);
}

/// zct checks the methods of what a function returns for each type that
/// checked code calls them with.
fn Range(comptime T: type) type {
    return struct {
        low: T,
        high: T,

        const Self = @This();

        fn init(low: T, high: T) Self {
            return .{ .low = low, .high = high };
        }

        fn size(self: Self) T {
            assert(self.low <= self.high);
            return self.high - self.low;
        }

        fn next(self: *Self) T {
            // expect: 257:32: error: cannot prove self.over() + 1 <= 255 (u8 overflow)
            // expect: 257:32: note: known facts: self.over() >= 0, self.over() <= 255
            // expect: 257:32: note: the facts allow self.over() = 255
            // expect: 257:32: note: to fix: assert a bound at the start of the function, or use '+%'
            // expect: 290:20: note: when 'next' is called here with T = u8
            // expect: 257:32: error: cannot prove self.over() + 1 <= 65535 (u16 overflow)
            // expect: 257:32: note: known facts: self.over() >= 0, self.over() <= 65535
            // expect: 257:32: note: the facts allow self.over() = 65535
            // expect: 257:32: note: to fix: assert a bound at the start of the function, or use '+%'
            // expect: 291:27: note: when 'next' is called here with T = u16
            return self.over() + 1;
        }

        fn over(self: *const Self) T {
            return self.high;
        }

        fn as(self: Self, comptime U: type, x: U) U {
            // expect: 271:22: error: cannot prove x + 1 <= 4294967295 (u32 overflow)
            // expect: 271:22: note: known facts: x >= 0, x <= 4294967295
            // expect: 271:22: note: the facts allow x = 4294967295
            // expect: 271:22: note: to fix: assert a bound at the start of the function, or use '+%'
            // expect: 291:38: note: when 'as' is called here with T = u8, U = u32
            _ = self;
            return x + 1;
        }

        fn idle(self: Self) T {
            return self.low + 1;
        }
    };
}

fn ranges(a: Range(u8), b: *Range(u16)) u32 {
    // expect: 291:16: error: cannot prove a.low <= a.high (precondition)
    // expect: 291:16: note: known facts: a.low >= 0, a.low <= 255, a.high >= 0, a.high <= 255
    // expect: 291:16: note: the facts allow a.high = 0, a.low = 1
    // expect: 242:13: note: precondition of 'size' declared here
    // expect: 291:36: error: cannot prove n + a.size() + b.next() + a.as(u32, 7) <= 4294967295 (u32 overflow)
    // expect: 291:36: note: known facts: n >= 0, n <= 255, a.size() >= 0, a.size() <= 255, n + a.size() <= 4294967295, b.next() >= 0, b.next() <= 65535, n + a.size() + b.next() <= 4294967295, a.as(7) >= 0, a.as(7) <= 4294967295
    // expect: 291:36: note: the facts allow n = 0, a.size() = 0, b.next() = 1, a.as(7) = 4294967295
    // expect: 291:36: note: to fix: assert a bound at the start of the function, or use '+%'
    var c = Range(u8).init(1, 9);
    const n: u32 = c.next();
    return n + a.size() + b.next() + a.as(u32, 7);
}

/// zct does not check a function in the body of another, so the overflow
/// goes unseen: calls of it count as unchecked.
fn local(x: u8) u8 {
    const S = struct {
        fn wild(y: u8) u8 {
            return y + 1;
        }
    };
    return S.wild(x) / 2;
}

/// A method that calls itself.
const Walk = struct {
    left: u8,

    //@ decreases n
    fn down(w: Walk, n: u8) u8 {
        if (n == 0) return w.left;
        return w.down(n - 1);
    }

    //@ decreases n
    fn stuck(w: Walk, n: u8) u8 {
        // expect: 322:16: error: cannot prove n < n (recursion measure)
        // expect: 322:16: note: known facts: n >= 0, n <= 255, n != 0
        // expect: 322:16: note: the facts allow n = 1
        // expect: 315:19: note: measure of 'stuck' declared here
        if (n == 0) return w.left;
        return w.stuck(n);
    }

    //@ decreases n
    fn unmeasured(w: Walk, n: u8) u8 {
        // expect: 329:16: error: cannot prove the recursion ends: 'helper' has no 'decreases'
        if (n == 0) return w.left;
        return w.helper(n - 1);
    }

    fn helper(w: Walk, n: u8) u8 {
        return w.unmeasured(n);
    }
};

/// A function that a field or a parameter holds may be any.
fn indirect(f: *const fn (u8) u8, c: *Counter) u8 {
    // expect: 347:14: error: cannot prove x + 1 <= 255 (u8 overflow)
    // expect: 347:14: note: known facts: f(1) >= 0, f(1) <= 255
    // expect: 347:14: note: the facts allow f(1) = 255
    // expect: 347:14: note: to fix: assert a bound at the start of the function, or use '+%'
    const x: u8 = f(1);
    c.n = 3;
    _ = f(2);
    assert(c.n == 3);
    return x + 1;
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    var c: Counter = .{ .n = 1 };
    try expectEqual(8, below(c, 7));
    try expectEqual(1, named(c));
    c.bumpTwice();
    try expectEqual(3, c.n);
    unchanged();
    var p: Pair = .{ .a = c, .b = c, .n = 3 };
    try expectEqual(8, chained(&p));
    try expectEqual(0, inArm(false));
    loopedReads(3);
    looped(0);
    renamed(0, &c);
    try expectEqual(255, colors(.red));
    var s: geometry.Shape = .dot;
    try expectEqual(0, elsewhere(.{ .x = 3 }, &s));
    try expectEqual(5, generic(.{ .items = &.{5} }));
    var r: Range(u16) = .{ .low = 1, .high = 2 };
    try expectEqual(10 + 1 + 3 + 8, ranges(.{ .low = 1, .high = 2 }, &r));
    try expectEqual(1, local(1));
    const w: Walk = .{ .left = 2 };
    try expectEqual(2, w.down(3));
    try expectEqual(2, w.stuck(0));
    try expectEqual(2, w.unmeasured(3));
}

const Register = struct {
    n: u8,

    fn clear(r: *volatile Register) void {
        r.n = 0;
    }
};

/// zct cannot read the parameter's type, which may be a pointer, so the call
/// may write the local.
fn cleared() void {
    // expect: 393:5: error: cannot prove r.n == 3 (assert)
    // expect: 393:5: note: no known facts share a variable with the claim
    // expect: 393:5: note: the facts allow r.n = 0
    var r: Register = .{ .n = 3 };
    r.clear();
    assert(r.n == 3);
}

fn clearedThrough(r: *Register) void {
    // expect: 402:5: error: cannot prove r.n == 3 (assert)
    // expect: 402:5: note: no known facts share a variable with the claim
    // expect: 402:5: note: the facts allow r.*.n = 0
    r.n = 3;
    r.clear();
    assert(r.n == 3);
}
// expect: 275:29: note: 'T' is a type zct cannot read, so it assumes that operations on its values do not trap
// expect: 298:9: note: 'wild' is unchecked: zct does not check a function declared in the body of another
// expect: 298:9: note: 'wild' is unchecked: zct assumes only its signature where checked code calls it
// expect: 343:19: note: 'f' is unchecked: zct cannot find its declaration, so it assumes only its result's type where checked code calls it
// expect: 381:9: note: '*volatile Register' is a type zct cannot read, so it assumes that operations on its values do not trap
// expect: lib/geometry.zig:16:9: note: 'origin' is unchecked: zct assumes only its signature where checked code calls it
// expect: lib/geometry.zig:34:9: note: 'reset' is unchecked: zct assumes only its signature where checked code calls it
// expect: lib/geometry.zig:45:13: note: 'at' is unchecked: zct assumes only its signature where checked code calls it
// expect: 218:5: note: 's.reset' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 225:12: note: 'xs.at' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 43 functions checked, 0 laws proven, 0 trusted, 6 unchecked calls, 0 calls from unchecked code, 2 unchecked operations, 2 ownership gaps
