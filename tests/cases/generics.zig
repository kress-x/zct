//! Generic functions: zct checks a generic function once for each list of
//! types that checked code calls it with, as Zig compiles it once for each,
//! and adds to each error in its body a note that names the call. A
//! generic function that no checked code calls is unchecked, and the
//! summary lists it.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// Checked with T = u8 and with T = i32, and once more with T = u16 for
/// `max3`.
//@ ensures |r| r >= a
//@ ensures |r| r >= b
fn max(comptime T: type, a: T, b: T) T {
    if (a > b) return a;
    return b;
}

/// `a + 1` overflows u8 when `a` is 255, and u16 when it is 65535: each
/// instance has its own error.
fn inc(comptime T: type, a: T) T {
    // expect: 32:14: error: cannot prove a + 1 <= 255 (u8 overflow)
    // expect: 32:14: note: known facts: a >= 0, a <= 255
    // expect: 32:14: note: the facts allow a = 255
    // expect: 32:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 222:9: note: when 'inc' is called here with T = u8
    // expect: 32:14: error: cannot prove a + 1 <= 65535 (u16 overflow)
    // expect: 32:14: note: known facts: a >= 0, a <= 65535
    // expect: 32:14: note: the facts allow a = 65535
    // expect: 32:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 223:9: note: when 'inc' is called here with T = u16
    return a + 1;
}

/// `w + 1` overflows only when T is u8, so only that instance has an
/// error.
fn widen(comptime T: type, a: u8) T {
    // expect: 44:14: error: cannot prove w + 1 <= 255 (u8 overflow)
    // expect: 44:14: note: known facts: a >= 0, a <= 255
    // expect: 44:14: note: the facts allow a = 255
    // expect: 44:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 225:9: note: when 'widen' is called here with T = u8
    const w: T = a;
    return w + 1;
}

/// The precondition is the caller's to prove, whatever T is.
fn dec(comptime T: type, a: T) T {
    assert(a > 0);
    return a - 1;
}

/// The type of `x` is the argument's. Both calls make the same instance,
/// checked once, and each error in it gets the note.
fn square(x: anytype) @TypeOf(x) {
    // expect: 64:14: error: cannot prove x * x <= 255 (u8 overflow)
    // expect: 64:14: note: known facts: x >= 0, x <= 255
    // expect: 64:14: note: to fix: assert a bound at the start of the function, or use '*%'
    // expect: 227:9: note: when 'square' is called here with @TypeOf(x) = u8
    // expect: 64:18: error: cannot prove x * x + 1 <= 255 (u8 overflow)
    // expect: 64:18: note: known facts: x >= 0, x <= 255, x * x <= 255
    // expect: 64:18: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 227:9: note: when 'square' is called here with @TypeOf(x) = u8
    return x * x + 1;
}

/// The note spells the argument's type in full.
fn lastIndex(xs: anytype) usize {
    // expect: 79:19: error: cannot prove xs.len - 1 >= 0 (usize overflow)
    // expect: 79:19: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615
    // expect: 79:19: note: the facts allow xs.len = 0
    // expect: 79:19: note: to fix: assert a bound at the start of the function, or use '-%'
    // expect: 133:9: note: when 'lastIndex' is called here with @TypeOf(xs) = []u8
    // expect: 79:19: error: cannot prove xs.len - 1 >= 0 (usize overflow)
    // expect: 79:19: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615
    // expect: 79:19: note: the facts allow xs.len = 0
    // expect: 79:19: note: to fix: assert a bound at the start of the function, or use '-%'
    // expect: 229:9: note: when 'lastIndex' is called here with @TypeOf(xs) = []const u8
    return xs.len - 1;
}

/// The note spells each type as Zig does.
fn ignore(x: anytype, n: u8) u8 {
    // expect: 110:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    // expect: 110:14: note: known facts: n >= 0, n <= 255
    // expect: 110:14: note: the facts allow n = 255
    // expect: 110:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 128:9: note: when 'ignore' is called here with @TypeOf(x) = [2]u8
    // expect: 110:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    // expect: 110:14: note: known facts: n >= 0, n <= 255
    // expect: 110:14: note: the facts allow n = 255
    // expect: 110:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 129:9: note: when 'ignore' is called here with @TypeOf(x) = [3]u8
    // expect: 110:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    // expect: 110:14: note: known facts: n >= 0, n <= 255
    // expect: 110:14: note: the facts allow n = 255
    // expect: 110:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 130:9: note: when 'ignore' is called here with @TypeOf(x) = *u8
    // expect: 110:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    // expect: 110:14: note: known facts: n >= 0, n <= 255
    // expect: 110:14: note: the facts allow n = 255
    // expect: 110:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 131:9: note: when 'ignore' is called here with @TypeOf(x) = *const u8
    // expect: 110:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    // expect: 110:14: note: known facts: n >= 0, n <= 255
    // expect: 110:14: note: the facts allow n = 255
    // expect: 110:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 132:9: note: when 'ignore' is called here with @TypeOf(x) = []const error{Bad}!u8
    _ = x;
    return n + 1;
}

/// The note names each type the instance binds, in the order of the
/// parameters.
fn both(comptime T: type, x: anytype, a: T) T {
    // expect: 122:14: error: cannot prove a + 1 <= 255 (u8 overflow)
    // expect: 122:14: note: known facts: a >= 0, a <= 255
    // expect: 122:14: note: the facts allow a = 255
    // expect: 122:14: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 231:9: note: when 'both' is called here with T = u8, @TypeOf(x) = i32
    _ = x;
    return a + 1;
}

/// `[2]u8` and `[3]u8` make two instances of `ignore`, and `[]u8` and
/// `[]const u8` make two of `lastIndex`.
fn spell(arr: [2]u8, arr3: [3]u8, p: *u8, q: *const u8, r: []const error{Bad}!u8, ys: []u8, n: u8) void {
    _ = ignore(arr, n);
    _ = ignore(arr3, n);
    _ = ignore(p, n);
    _ = ignore(q, n);
    _ = ignore(r, n);
    _ = lastIndex(ys);
}

/// `@TypeOf` names a parameter's type in any function.
fn twice(x: u8) @TypeOf(x) {
    return x +% x;
}

/// `@TypeOf` takes only a parameter for now, not a local, even after a
/// call of `twice`, whose parameter is also called `x`.
fn local(a: u8) u8 {
    // expect: 147:14: error: unsupported construct: type '@TypeOf(x)'
    _ = twice(a);
    const x: u8 = a;
    const y: @TypeOf(x) = x;
    return y;
}

/// A call in a loop's condition is translated on each pass.
fn countTo(a: u8, b: u8) u8 {
    var i: u8 = 0;
    while (i < max(u8, a, b)) {
        i += 1;
    }
    return i;
}

/// Passes its own T on to `max`.
fn max3(comptime T: type, a: T, b: T, c: T) T {
    return max(T, max(T, a, b), c);
}

/// A parameter's type may name T.
fn firstOf(comptime T: type, xs: []const T) T {
    assert(xs.len > 0);
    return xs[0];
}

/// zct assumes the contract of a trusted generic function, whatever T is,
/// and checks no instance of it.
//@ trusted
//@ ensures |r| r <= hi
fn atMost(comptime T: type, x: T, hi: T) T {
    return @min(x, hi);
}

/// No checked code calls it, so zct does not check it.
fn idle(comptime T: type, a: T) T {
    return a + 1;
}

/// zct does not check a call that passes a comptime value, nor a call
/// that passes an address for an `anytype` parameter.
fn fill(comptime T: type, comptime n: usize, a: T) [n]T {
    return @splat(a);
}

fn useFill(a: u8) [2]u8 {
    // expect: 192:12: error: unsupported construct: call of 'fill', which has a 'comptime' parameter
    return fill(u8, 2, a);
}

fn useIgnore(v: u8) u8 {
    // expect: 197:12: error: unsupported construct: call of 'ignore' with an address for its 'anytype' parameter 'x'
    return ignore(&v, 0);
}

/// Calls itself with `?T`, so it has no end of instances: zct stops at a
/// limit. Zig never ends compiling a call of it either, so the test does
/// not reach it.
fn grow(comptime T: type, a: T) T {
    // expect: 206:9: error: unsupported construct: call of 'grow', which would make more than 32 instances of it
    // expect: 206:9: note: when 'grow' is called here with T = ???????????????????????????????u8
    _ = grow(?T, null);
    return a;
}

fn start(a: u8) u8 {
    return grow(u8, a);
}

fn user(a: u8, b: u8, c: i32, d: i32, e: u16, xs: []const u8) i32 {
    // expect: 226:9: error: cannot prove a > 0 (precondition)
    // expect: 226:9: note: known facts: a >= 0, a <= 255, b >= 0, b <= 255, m >= 0, m <= 255, a <= m, b <= m
    // expect: 226:9: note: the facts allow a = 0, m = 0, b = 0
    // expect: 49:5: note: precondition of 'dec' declared here
    const m = max(u8, a, b);
    assert(m >= a);
    const n = max(i32, c, d);
    _ = inc(u8, m);
    _ = inc(u16, e);
    _ = widen(u16, a);
    _ = widen(u8, a);
    _ = dec(u8, a);
    _ = square(a);
    _ = square(b);
    _ = lastIndex(xs);
    _ = twice(a);
    _ = both(u8, c, a);
    _ = max3(u16, e, e, e);
    if (xs.len > 0) _ = firstOf(u8, xs);
    const k = atMost(u8, a, 10);
    assert(k <= 10);
    return n;
}

// expect: 175:1: note: 'atMost' is trusted: zct does not check its body
// expect: 180:1: note: 'idle' is unchecked: no checked code calls this generic function
// expect: 186:1: note: 'fill' is unchecked: no checked code calls this generic function
// expect: zct: 19 functions checked, 1 trusted, 0 unchecked calls, 0 calls from unchecked code

test "each function runs on values that do not trap" {
    const xs = [_]u8{ 1, 2 };
    _ = user(1, 2, 3, 4, 5, &xs);
    _ = countTo(1, 2);
    _ = useFill(1);
    _ = useIgnore(1);
    _ = local(1);
    var v: u8 = 1;
    const rs = [_]error{Bad}!u8{error.Bad};
    var ws = [_]u8{1};
    spell(.{ 1, 2 }, .{ 1, 2, 3 }, &v, &v, &rs, &ws, 1);
}
