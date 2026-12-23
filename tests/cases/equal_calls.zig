//! Two calls of one function on the same arguments give one value when its
//! result depends on them, and on memory that no code wrote in between,
//! alone (contracts spec, "Postconditions"). Any other two calls are two
//! values.

//@ check

const std = @import("std");
const assert = std.debug.assert;

fn half(n: u32) u32 {
    return n / 2;
}

fn sameTwice(n: u32) u32 {
    if (half(n) == 0) return 0;
    return half(n) - 1;
}

fn first(xs: []const u8) u8 {
    if (xs.len == 0) return 0;
    return xs[0];
}

fn untouched(xs: []u8, ys: []u16) void {
    const a = first(xs);
    if (ys.len > 0) ys[0] = 1;
    assert(a == first(xs));
}

fn written(xs: []u8) void {
    // expect: 37:5: error: cannot prove a == first(xs) (assert)
    // expect: 37:5: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, a >= 0, a <= 255, xs.len > 0, xs[0] >= 0, xs[0] <= 255, xs[0] == 7
    // expect: 37:5: note: the facts allow first(xs) = 7, xs.len = 1, xs[0] = 7, a = 0
    const a = first(xs);
    if (xs.len > 0) xs[0] = 7;
    assert(a == first(xs));
}

var calls: u32 = 0;

fn counted(n: u32) u32 {
    calls +%= 1;
    return n +% calls;
}

fn variable(n: u32) void {
    // expect: 52:5: error: cannot prove a == counted(n) (assert)
    // expect: 52:5: note: known facts: a >= 0, a <= 4294967295
    // expect: 52:5: note: the facts allow counted(n) = 0, a = 1
    const a = counted(n);
    assert(a == counted(n));
}

/// Calls `counted`, so its result may differ too.
fn through(n: u32) u32 {
    return counted(n) / 2;
}

fn indirect(n: u32) void {
    // expect: 65:5: error: cannot prove a == through(n) (assert)
    // expect: 65:5: note: known facts: a >= 0, a <= 4294967295
    // expect: 65:5: note: the facts allow through(n) = 0, a = 1
    const a = through(n);
    assert(a == through(n));
}

/// Writes through its parameter.
fn take(xs: []u8) u8 {
    if (xs.len == 0) return 0;
    xs[0] = xs[0] +% 1;
    return xs[0];
}

fn writes(xs: []u8) void {
    // expect: 80:5: error: cannot prove a == take(xs) (assert)
    // expect: 80:5: note: known facts: a >= 0, a <= 255
    // expect: 80:5: note: the facts allow take(xs) = 0, a = 1
    const a = take(xs);
    assert(a == take(xs));
}

const Range = struct {
    low: u32,
    high: u32,

    fn size(r: *const Range) u32 {
        return if (r.low < r.high) r.high - r.low else 0;
    }
};

fn method(r: *const Range) u32 {
    if (r.size() == 0) return 1;
    return 10 / r.size();
}

fn methodAfterWrite(r: *Range) u32 {
    // expect: 104:15: error: cannot prove r.size() != 0 (division by zero)
    // expect: 104:15: note: known facts: r.size() >= 0, r.size() <= 4294967295
    // expect: 104:15: note: the facts allow r.size() = 0
    // expect: 104:15: note: to fix: test 'if (r.size() != 0)' first, or assert it at the start of the function
    if (r.size() == 0) return 1;
    r.high = r.low;
    return 10 / r.size();
}

fn low(n: u32) u32 {
    return n;
}

fn high(n: u32) u32 {
    return n +| 100;
}

/// Two functions on the same argument.
fn otherFunction(n: u32) void {
    // expect: 121:5: error: cannot prove high(n) <= 5 (assert)
    // expect: 121:5: note: known facts: n >= 0, n <= 4294967295
    // expect: 121:5: note: the facts allow high(n) = 100, n +| 100 = 100, n = 0
    if (low(n) > 5) return;
    assert(high(n) <= 5);
}

fn letters(n: u32) []const u8 {
    return if (n < 4) "abc"[0..n] else "abc";
}

fn noLetters(_: u32) []const u8 {
    return "";
}

fn numbers(_: u32) []const u16 {
    return &.{ 1, 2 };
}

fn otherSlice(n: u32) u8 {
    // expect: 142:24: error: cannot prove 2 < noLetters(n).len (index out of bounds)
    // expect: 142:24: note: known facts: noLetters(n).len >= 0, noLetters(n).len <= 18446744073709551615
    // expect: 142:24: note: the facts allow noLetters(n).len = 0
    // expect: 142:24: note: to fix: test 'if (2 < noLetters(n).len)' first, or assert it at the start of the function
    if (letters(n).len != 3) return 0;
    return noLetters(n)[2];
}

/// And of another element type.
fn otherElement(n: u32) u16 {
    // expect: 152:22: error: cannot prove 2 < numbers(n).len (index out of bounds)
    // expect: 152:22: note: known facts: numbers(n).len >= 0, numbers(n).len <= 18446744073709551615
    // expect: 152:22: note: the facts allow numbers(n).len = 0
    // expect: 152:22: note: to fix: test 'if (2 < numbers(n).len)' first, or assert it at the start of the function
    if (letters(n).len != 3) return 0;
    return numbers(n)[2];
}

fn same(xs: []const u8) []const u8 {
    return xs;
}

/// The slices are no numbers, though `letters` takes one where `same` takes
/// a slice.
fn otherSlices(n: u32, xs: []const u8, ys: []const u8) void {
    // expect: 167:5: error: cannot prove same(ys).len <= 3 (assert)
    // expect: 167:5: note: known facts: ys.len >= 0, ys.len <= 18446744073709551615
    // expect: 167:5: note: the facts allow same(ys).len = 4, ys.len = 4
    if (letters(n).len > 3) return;
    if (same(xs).len > 3) return;
    assert(same(ys).len <= 3);
}

/// Each prong of the `inline` one may call an instance of its own.
const Value = union(enum) { a: u8, b: u16, c: u32, d: u64, e: i8, f: i16, g: i32, h: i64, i: u7, j: u9 };

fn widest(x: anytype) u8 {
    _ = x;
    return 1;
}

fn manyInstances(v: Value) u8 {
    return switch (v) {
        inline else => |x| widest(x),
    };
}

// expect: zct: 26 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(1, sameTwice(4));
    var xs = [_]u8{7};
    var ys = [_]u16{3};
    untouched(&xs, &ys);
    written(&xs);
    try std.testing.expectEqual(0, through(0) / 2);
    try std.testing.expectEqual(8, take(&xs));
    const r: Range = .{ .low = 2, .high = 4 };
    try std.testing.expectEqual(5, method(&r));
    try std.testing.expectEqual(1, manyInstances(.{ .d = 4 }));
    try std.testing.expect(@TypeOf(variable) == @TypeOf(indirect));
    // Each of these fails for other arguments.
    otherFunction(6);
    try std.testing.expectEqual(0, otherSlice(2));
    try std.testing.expectEqual(0, otherElement(2));
    otherSlices(1, "a", "b");
    _ = .{ writes, methodAfterWrite };
}
