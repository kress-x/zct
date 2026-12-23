//@ check
//! What code does to a value of a type zct cannot read, such as an index, a
//! `.?` or a sum, zct assumes not to trap. It counts each such place once,
//! and the summary names each type. What such an operation gives may be
//! anything of its type, and what it writes may change any memory.
const std = @import("std");
const assert = std.debug.assert;

/// zct reads no untagged unions, but it knows the types of their fields.
const Bits = union { small: u8, large: u64 };

/// Zig checks that `small` is the field in use, and zct assumes it.
fn small(b: Bits) u8 {
    return b.small;
}

/// A field has the range of its type, ...
fn halved(b: Bits) u8 {
    const x: u32 = b.small;
    return @intCast(x);
}

/// ... and no more.
fn grown(b: Bits) u8 {
    // expect: 29:20: error: cannot prove b.small + 1 <= 255 (u8 overflow)
    // expect: 29:20: note: known facts: b.small >= 0, b.small <= 255
    // expect: 29:20: note: the facts allow b.small = 255
    // expect: 29:20: note: to fix: assert a bound at the start of the function, or use '+%'
    return b.small + 1;
}

/// Reading a field of a struct cannot trap, so it does not count.
const Holder = struct { bits: Bits, count: u8 };

fn counted(h: Holder) u8 {
    return h.count;
}

/// An index and a `.?` count as one operation each.
fn lane(pointers: @Vector(2, ?*const u8)) u8 {
    return pointers[1].?.*;
}

/// The sum of two such values is one too.
fn added(a: u200, b: u200) u200 {
    return a + b * 2 - @min(a, b);
}

fn cast(a: u200) u8 {
    return @intCast(a);
}

/// What the cast gives fits a `u8`, and no less.
fn castMore(a: u200) u8 {
    // expect: 60:14: error: cannot prove x + 1 <= 255 (u8 overflow)
    // expect: 60:14: note: known facts: @intCast(a) >= 0, @intCast(a) <= 255
    // expect: 60:14: note: the facts allow @intCast(a) = 255
    // expect: 60:14: note: to fix: assert a bound at the start of the function, or use '+%'
    const x: u8 = @intCast(a);
    return x + 1;
}

/// A loop over such a value runs any number of times.
fn total(a: std.ArrayList(u8)) u32 {
    // expect: 70:25: error: cannot prove n + x <= 4294967295 (u32 overflow)
    // expect: 70:25: note: known facts: n >= 0, n <= 4294967295, a.items[n2] >= 0, a.items[n2] <= 255
    // expect: 70:25: note: the facts allow n = 4294967295, a.items[n2] = 1
    // expect: 70:25: note: to fix: assert a bound at the start of the function, state a loop invariant, or use '+%='
    var n: u32 = 0;
    for (a.items) |x| n += x;
    return n;
}

/// The write may change what `n` points at.
fn written(b: *Bits, n: *u8) void {
    // expect: 81:5: error: cannot prove n.* == 1 (assert)
    // expect: 81:5: note: no known facts share a variable with the claim
    // expect: 81:5: note: the facts allow n.* = 0
    n.* = 1;
    b.small = 2;
    assert(n.* == 1);
}

/// It changes no local whose address nothing holds.
fn kept(b: *Bits) void {
    var n: u8 = 1;
    if (b.small == 3) n = 2;
    b.small = 2;
    assert(n <= 2);
}

/// A write of a field forgets the value, though not the other fields.
fn replaced(h: Holder) u8 {
    var copy = h;
    copy.count = 3;
    copy.bits.small = 1;
    const list = [_]u8{ 1, 2, 3, 4 };
    return list[copy.count];
}

/// An index into a slice is checked, though its element is opaque.
fn picked(all: []const Bits, i: usize) u8 {
    // expect: 110:15: error: cannot prove i < all.len (index out of bounds)
    // expect: 110:15: note: known facts: all.len >= 0, all.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615
    // expect: 110:15: note: the facts allow all.len = 0, i = 0
    // expect: 110:15: note: to fix: test 'if (i < all.len)' first, or assert it at the start of the function
    // expect: 14:14: note: 'Bits' is a type zct cannot read, so it assumes that operations on its values do not trap
    // expect: 41:20: note: '@Vector(2, ?*const u8)' is a type zct cannot read, so it assumes that operations on its values do not trap
    // expect: 46:14: note: 'u200' is a type zct cannot read, so it assumes that operations on its values do not trap
    return all[i].small;
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(1, small(.{ .small = 1 }));
    try expectEqual(1, halved(.{ .small = 1 }));
    try expectEqual(2, grown(.{ .small = 1 }));
    try expectEqual(4, counted(.{ .bits = .{ .small = 1 }, .count = 4 }));
    const byte: u8 = 6;
    try expectEqual(6, lane(.{ null, &byte }));
    try expectEqual(4, added(1, 2));
    try expectEqual(7, cast(7));
    try expectEqual(8, castMore(7));
    try expectEqual(0, total(.empty));
    var bits: Bits = .{ .small = 1 };
    var n: u8 = 0;
    written(&bits, &n);
    kept(&bits);
    try expectEqual(4, replaced(.{ .bits = bits, .count = 1 }));
    try expectEqual(2, picked(&.{bits}, 0));
}
// expect: zct: 13 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 15 unchecked operations, 0 ownership gaps
