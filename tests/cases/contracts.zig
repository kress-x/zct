//! Contracts: the leading asserts are the precondition and callers prove
//! it, `ensures` holds at every return and callers get it, a `comptime
//! assert` is a fact, and a trusted function's contract is assumed.
//! Provisional name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// The leading assert is the precondition, so the indexing is safe.
fn get(xs: []const u8, i: usize) u8 {
    assert(i < xs.len);
    return xs[i];
}

/// An assert after a `const` is a claim to prove, not a precondition.
fn late(xs: []const u8, i: usize) u8 {
    // expect: 19:5: error: cannot prove j < xs.len (assert)
    const j = i;
    assert(j < xs.len);
    return xs[j];
}

/// A ghost precondition, which the compiled program never evaluates.
fn first(xs: []const u8) u8 {
    //@ assert(xs.len > 0);
    return xs[0];
}

/// Breaks `get`'s precondition with the arguments put in.
fn pastEnd(xs: []const u8) u8 {
    // expect: 32:12: error: cannot prove xs.len < xs.len (precondition)
    return get(xs, xs.len);
}

/// Keeps `get`'s precondition.
fn second(xs: []const u8) u8 {
    assert(xs.len > 1);
    return get(xs, 1);
}

/// Breaks the postcondition on one path.
//@ ensures |r| r <= xs.len
fn tooFar(xs: []const u8, stop: bool) usize {
    // expect: 47:9: error: cannot prove (xs.len + 1) <= xs.len (postcondition)
    assert(xs.len < 100);
    if (stop) {
        return xs.len + 1;
    }
    return xs.len;
}

/// Several `ensures` lines, which must all hold.
//@ ensures |r| r >= lo
//@ ensures |r| r <= hi
fn clamp(x: u8, lo: u8, hi: u8) u8 {
    assert(lo <= hi);
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

/// Uses both of `clamp`'s postconditions to prove the index in bounds.
fn band(table: []const u8, x: u8) u8 {
    assert(table.len == 11);
    const c = clamp(x, 10, 20);
    return table[c - 10];
}

/// Wraps a call zct cannot translate, so its contract is assumed.
//@ trusted
//@ ensures |r| r <= xs.len
fn count(xs: []const u8, v: u8) usize {
    return std.mem.count(u8, xs, &.{v});
}

/// Uses `count`'s postcondition to prove the index in bounds.
fn lastSlot(xs: []const u8, v: u8) u8 {
    const n = count(xs, v);
    if (n > 0) return xs[n - 1];
    return 0;
}

fn byteOrZero(xs: []const u8) u8 {
    if (xs.len > 0) return xs[0];
    return 0;
}

/// Two calls are two values, even with the same arguments: here the
/// second call sees the write between them.
fn twoCalls(xs: []u8) void {
    // expect: 95:5: error: cannot prove a == b (assert)
    const a = byteOrZero(xs);
    if (xs.len > 0) xs[0] = a +% 1;
    const b = byteOrZero(xs);
    assert(a == b);
}

const word: u32 = @sizeOf(u64);

/// The compiler proves the comptime assert, so zct takes it as a fact.
fn words(bytes: u32) u32 {
    comptime assert(word > 0);
    return bytes / word;
}

fn isAscii(c: u8) bool {
    return c < 128;
}

/// A precondition that calls a function, which unfolds where a caller must
/// prove it.
fn asciiOnly(c: u8) u8 {
    assert(isAscii(c));
    return c;
}

fn callsAsciiOnly() u8 {
    return asciiOnly('a');
}

fn callsAsciiOnlyOfAny(c: u8) u8 {
    // expect: 123:12: error: cannot prove isAscii(c) (precondition)
    return asciiOnly(c);
}

/// Floats are opaque, so zct cannot prove anything about their values.
//@ ensures |r| r == a + b
fn fsum(a: f64, b: f64) f64 {
    // expect: 130:5: error: cannot prove (a + b) == a + b (postcondition)
    return a + b;
}

test "the checked functions run as plain Zig" {
    const xs = [_]u8{ 1, 2, 3, 2 };
    const table: [11]u8 = @splat(0);
    try std.testing.expectEqual(2, get(&xs, 1));
    try std.testing.expectEqual(3, late(&xs, 2));
    try std.testing.expectEqual(1, first(&xs));
    _ = &pastEnd;
    try std.testing.expectEqual(2, second(&xs));
    try std.testing.expectEqual(4, tooFar(&xs, false));
    try std.testing.expectEqual(15, clamp(15, 10, 20));
    try std.testing.expectEqual(0, band(&table, 30));
    try std.testing.expectEqual(2, count(&xs, 2));
    try std.testing.expectEqual(2, lastSlot(&xs, 2));
    var empty: [0]u8 = .{};
    twoCalls(&empty);
    try std.testing.expectEqual(2, words(16));
    try std.testing.expectEqual('a', callsAsciiOnly());
    try std.testing.expectEqual(3.0, fsum(1.0, 2.0));
}
