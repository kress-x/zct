//! The standard library (zig-subset spec, "Standard library contracts"):
//! zct knows the contracts of the functions that src/std_table.zig
//! declares, knows the values of `std.math.maxInt` and `std.math.minInt`,
//! and gives `@min` and `@max` the types Zig gives them. A call to any
//! other function of `std` is an unchecked call.
//@ check
const std = @import("std");
const assert = std.debug.assert;
const mem = std.mem;
const maxInt = std.math.maxInt;
const limit: u8 = 10;

/// The index that `indexOfScalar` finds is in bounds of the slice it
/// searched, ...
fn viaIf(xs: []const u8) u8 {
    if (std.mem.indexOfScalar(u8, xs, 0)) |i| return xs[i];
    return 0;
}

/// ... also through a `const`, ...
fn viaConst(xs: []const u8) u8 {
    const found = std.mem.indexOfScalar(u8, xs, 0);
    if (found) |i| return xs[i];
    return 0;
}

/// ... through `orelse`, ...
fn viaOrelse(xs: []const u8) u8 {
    const i = std.mem.indexOfScalar(u8, xs, 0) orelse return 0;
    return xs[i];
}

/// ... and through `.?` once the result is known not to be null, here
/// called through the alias `mem`.
fn viaUnwrap(xs: []const u8) u8 {
    const found = mem.indexOfScalar(u8, xs, 0);
    if (found == null) return 0;
    return xs[found.?];
}

/// The result may be null.
fn unchecked(xs: []const u8) u8 {
    // expect: 46:47: error: cannot prove std.mem.indexOfScalar(u8, xs, 0) != null (null unwrap)
    // expect: 46:47: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615
    // expect: 46:47: note: to fix: test 'if (std.mem.indexOfScalar(u8, xs, 0) != null)' first, or use 'orelse'
    const i = std.mem.indexOfScalar(u8, xs, 0).?;
    return xs[i];
}

/// The index is in bounds of the slice searched, not of another one.
fn otherSlice(xs: []const u8, ys: []const u8) u8 {
    // expect: 57:14: error: cannot prove i < ys.len (index out of bounds)
    // expect: 57:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, ys.len >= 0, ys.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615, i < xs.len
    // expect: 57:14: note: the facts allow ys.len = 0, i = 0, xs.len = 1
    // expect: 57:14: note: to fix: test 'if (i < ys.len)' first, or assert it at the start of the function
    const i = std.mem.indexOfScalar(u8, xs, 0) orelse return 0;
    return ys[i];
}

/// `eql` has no contract beyond its type.
fn same(xs: []const u8, ys: []const u8) bool {
    return std.mem.eql(u8, xs, ys);
}

/// A function of `std` that the table does not declare may write what its
/// arguments reach, but cannot change a length.
fn sort(xs: []u8) void {
    std.sort.pdq(u8, xs, {}, std.sort.asc(u8));
}

/// `maxInt` and `minInt` have their values in code, ...
fn top(x: u8) u16 {
    const m = std.math.maxInt(u8);
    const w: u16 = x;
    return w + m;
}

fn bottom(x: i8) i16 {
    const w: i16 = x;
    return w - std.math.minInt(i8);
}

/// ... through an alias, ...
fn below(x: u16) u16 {
    assert(x < maxInt(u16));
    return x + 1;
}

fn upTo(x: u16) u16 {
    // expect: 95:14: error: cannot prove x + 1 <= 65535 (u16 overflow)
    // expect: 95:14: note: known facts: x >= 0, x <= 65535
    // expect: 95:14: note: the facts allow x = 65535
    // expect: 95:14: note: to fix: assert a bound at the start of the function, or use '+%'
    assert(x <= maxInt(u16));
    return x + 1;
}

/// ... and in contracts.
//@ ensures |r| r <= std.math.maxInt(u8) - 1
fn notTop(x: u8) u8 {
    if (x == 255) return 0;
    return x;
}

/// `@min` gives a value no greater than each operand, and `@max` one no
/// less, equal to one of them.
fn clamp(xs: []const u8, i: usize) u8 {
    assert(xs.len > 0);
    return xs[@min(i, xs.len - 1)];
}

fn later(xs: []const u8, i: usize, j: usize) u8 {
    assert(i < xs.len and j < xs.len);
    return xs[@max(i, j)];
}

fn atLeastOne(n: u32, d: u32) u32 {
    return n / @max(d, 1);
}

fn pastEnd(xs: []const u8, i: usize) u8 {
    // expect: 126:14: error: cannot prove @min(i, xs.len) < xs.len (index out of bounds)
    // expect: 126:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615, @min(i, xs.len) <= i, @min(i, xs.len) <= xs.len, @min(i, xs.len) == i or @min(i, xs.len) == xs.len
    // expect: 126:14: note: the facts allow xs.len = 0, @min(i, xs.len) = 0, i = 0
    // expect: 126:14: note: to fix: test 'if (@min(i, xs.len) < xs.len)' first, or assert it at the start of the function
    return xs[@min(i, xs.len)];
}

/// `@max(i, j)` may be `j`, which nothing bounds.
fn onlyFirst(xs: []const u8, i: usize, j: usize) u8 {
    // expect: 136:14: error: cannot prove @max(i, j) < xs.len (index out of bounds)
    // expect: 136:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615, j >= 0, j <= 18446744073709551615, i < xs.len, i <= @max(i, j), j <= @max(i, j), @max(i, j) == i or @max(i, j) == j
    // expect: 136:14: note: the facts allow xs.len = 1, @max(i, j) = 1, i = 0, j = 1
    // expect: 136:14: note: to fix: test 'if (@max(i, j) < xs.len)' first, or assert it at the start of the function
    assert(i < xs.len);
    return xs[@max(i, j)];
}

/// The result type is Zig's: the smallest integer type that holds every
/// value the result can take, where an operand known at compile time
/// counts as its value. Here it is u8, though `k` is a u16, as `k` is
/// 200, ...
fn capped(x: u32) u8 {
    const k: u16 = 200;
    const m = @min(x, k);
    return m + 55;
}

/// ... and this sum can pass 255.
fn cappedOver(x: u32) u8 {
    // expect: 157:14: error: cannot prove m + 56 <= 255 (u8 overflow)
    // expect: 157:14: note: known facts: x >= 0, x <= 4294967295, @min(x, 200) <= x, @min(x, 200) <= 200, @min(x, 200) == x or @min(x, 200) == 200
    // expect: 157:14: note: the facts allow @min(x, 200) = 200, x = 200
    // expect: 157:14: note: to fix: assert a bound at the start of the function, or use '+%'
    const k: u16 = 200;
    const m = @min(x, k);
    return m + 56;
}

/// u4, as the file constant `limit` is 10.
fn toLimit(x: usize) u4 {
    return @min(x, limit);
}

/// i8 for operands u8, u16 and i8, as the error shows.
fn smallest(a: u8, b: u16, c: i8) i8 {
    // expect: 171:26: error: cannot prove @min(a, b, c) - 1 >= -128 (i8 overflow)
    // expect: 171:26: note: known facts: a >= 0, a <= 255, b >= 0, b <= 65535, c >= -128, c <= 127, @min(a, b) <= a, @min(a, b) <= b, @min(a, b) == a or @min(a, b) == b, @min(@min(a, b), c) <= @min(a, b), @min(@min(a, b), c) <= c, @min(@min(a, b), c) == @min(a, b) or @min(@min(a, b), c) == c, @min(@min(a, b), c) - 1 <= 127
    // expect: 171:26: note: the facts allow @min(@min(a, b), c) = -128, @min(a, b) = 0, c = -128, a = 0, b = 0
    // expect: 171:26: note: to fix: assert a bound at the start of the function, or use '-%'
    return @min(a, b, c) - 1;
}

/// u8 for operands i8 and u8, as the greater is never negative.
fn greatest(a: i8, b: u8) u8 {
    // expect: 180:23: error: cannot prove @max(a, b) + 1 <= 255 (u8 overflow)
    // expect: 180:23: note: known facts: a >= -128, a <= 127, b >= 0, b <= 255, a <= @max(a, b), b <= @max(a, b), @max(a, b) == a or @max(a, b) == b
    // expect: 180:23: note: the facts allow @max(a, b) = 255, a = 0, b = 255
    // expect: 180:23: note: to fix: assert a bound at the start of the function, or use '+%'
    return @max(a, b) + 1;
}

/// comptime_int when every operand is a literal.
fn literals() u8 {
    const n = @min(5, 6) + @max(250, 249);
    assert(n == 255);
    return n;
}

/// A loop's capture is not known at compile time, so `@max(m, x)` is a u8.
fn largest(xs: []const u8) u8 {
    var m: u8 = 0;
    for (xs) |x| m = @max(m, x);
    return m;
}

/// zct cannot tell whether a payload is known at compile time, so it
/// cannot give the result type.
fn payload(xs: []const u8, x: u8) u8 {
    // expect: 201:62: error: unsupported construct: operand of '@min' that zct cannot tell is known at compile time or not
    if (std.mem.indexOfScalar(u8, xs, x)) |i| return @min(x, i);
    return 0;
}
// expect: 68:5: note: 'std.sort.pdq' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 68:30: note: 'std.sort.asc' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: zct: 26 functions checked, 0 trusted, 2 unchecked calls, 0 calls from unchecked code

test "each function runs on values that do not trap" {
    var xs = [_]u8{ 3, 0, 1 };
    _ = viaIf(&xs);
    _ = viaConst(&xs);
    _ = viaOrelse(&xs);
    _ = viaUnwrap(&xs);
    _ = unchecked(&xs);
    _ = otherSlice(&xs, &xs);
    _ = same(&xs, &xs);
    sort(&xs);
    _ = top(1);
    _ = bottom(1);
    _ = below(1);
    _ = upTo(1);
    _ = notTop(1);
    _ = clamp(&xs, 5);
    _ = later(&xs, 0, 2);
    _ = atLeastOne(4, 0);
    _ = pastEnd(&xs, 0);
    _ = onlyFirst(&xs, 0, 1);
    _ = capped(7);
    _ = cappedOver(7);
    _ = toLimit(20);
    _ = smallest(1, 2, -3);
    _ = greatest(-1, 2);
    _ = literals();
    _ = largest(&xs);
    _ = payload(&xs, 3);
}
