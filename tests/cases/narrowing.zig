//@ check
//! What a test shows about a value read from memory or from a field holds
//! for each later read of it, until something may write there.
const std = @import("std");
const assert = std.debug.assert;

const Shape = union(enum) { circle: u8, square: struct { side: u8 }, none };
const Node = struct { shape: Shape, count: ?u32, id: u32 = 0 };

/// A test through a pointer.
//@ ensures |r| r <= 255
fn circle(s: *const Shape) u32 {
    if (s.* != .circle) return 0;
    return s.circle;
}

/// Tests of fields, also in one condition.
fn total(n: *const Node) u32 {
    if (n.count == null or n.shape != .square) return 0;
    if (n.shape.square.side > 9 or n.count.? > 9) return 0;
    return n.shape.square.side + n.count.?;
}

fn nested(n: Node) bool {
    return n.shape == .square and n.shape.square.side == 3;
}

/// A write to the field ends it.
fn cleared(n: *Node) u32 {
    // expect: 33:19: error: cannot prove n.count != null (null unwrap)
    if (n.count == null) return 0;
    n.count = null;
    return n.count.?;
}

/// So does a write to the whole, here through another pointer.
fn aliased(n: *Node, m: *Node, k: u32) u32 {
    // expect: 41:19: error: cannot prove n.count != null (null unwrap)
    if (n.count == null) return 0;
    m.* = .{ .shape = .none, .count = k };
    return n.count.?;
}

/// A write to another type of memory does not.
fn apart(n: *const Shape, x: *u32) u32 {
    if (n.* != .circle) return 0;
    x.* = 3;
    return n.circle;
}

/// Nor does one path end it for another.
fn onePath(n: *Shape, c: bool) u8 {
    if (n.* != .circle) return 0;
    if (c) {
        n.* = .none;
        return 1;
    }
    return n.circle;
}

fn otherPath(n: *Shape, c: bool) u8 {
    // expect: 65:14: error: cannot prove n == .circle (inactive union field)
    if (n.* != .circle) return 0;
    if (c) n.* = .none;
    return n.circle;
}

/// A loop that writes there ends it.
fn looped(n: *Shape, k: u8) void {
    // expect: 73:18: error: cannot prove n == .circle (inactive union field)
    if (n.* != .circle) return;
    for (0..k) |_| {
        assert(n.circle <= 255);
        n.* = .none;
    }
}

fn elements(xs: []const ?u8, i: usize) u8 {
    if (i >= xs.len) return 0;
    if (xs[i] == null) return 0;
    return xs[i].?;
}

fn otherElement(xs: []const ?u8, i: usize, j: usize) u8 {
    // expect: 88:17: error: cannot prove xs[j] != null (null unwrap)
    if (i >= xs.len or j >= xs.len) return 0;
    if (xs[i] == null) return 0;
    return xs[j].?;
}

/// Two reads of the same place are the same value.
fn reread(p: *const Node) void {
    const a = p.id;
    const b = p.*.id;
    assert(a == b);
}

fn failing(x: *Shape) error{Bad}!u8 {
    x.* = .none;
    return error.Bad;
}

/// A prong that writes is typed first, which must not end it for the others.
fn typed(n: *Shape, k: u8) error{Bad}!u8 {
    if (n.* != .circle) return 0;
    const x = switch (k) {
        0 => n.circle,
        1 => try failing(n),
        else => 2,
    };
    return x;
}

const Color = enum { red, green, blue };

/// A tested enum has the variant, or not, for the rest of the path.
fn enumTested(c: Color) u32 {
    if (c == .red) return 0;
    if (c != .green) {
        assert(c == .blue);
        return 1;
    }
    switch (c) {
        .red, .blue => unreachable,
        .green => return 2,
    }
}

fn enumTestedWrong(c: Color) u32 {
    // expect: 133:19: error: cannot prove this path is impossible (unreachable)
    if (c == .red) return 0;
    switch (c) {
        .green => unreachable,
        else => return 1,
    }
}

/// A new value of the variable is not the one tested.
fn enumChanged(c: Color, d: Color) void {
    // expect: 144:9: error: cannot prove e == .red (assert)
    var e = c;
    if (e == .red) {
        e = d;
        assert(e == .red);
    }
}

fn enumAssigned() void {
    var e: Color = .red;
    assert(e == .red);
    e = .blue;
    assert(e != .red);
}

/// The same bool tested twice takes the same path.
fn boolTested(c: bool, xs: []const u8) u8 {
    if (c and xs.len == 0) return 0;
    if (!c) return 1;
    if (c) return xs[0];
    unreachable;
}

/// A union not known to hold one variant may hold the others.
fn unionTested(s: Shape) u8 {
    if (s == .none) return 0;
    if (s == .circle) return 1;
    switch (s) {
        .none, .circle => unreachable,
        .square => |q| return q.side,
    }
}

fn unionTestedWrong(s: Shape) u8 {
    // expect: 176:14: error: cannot prove s == .circle (inactive union field)
    if (s == .none) return 0;
    return s.circle;
}

const Pair = struct { a: u32, b: u32 };

//@ trusted
fn setB(p: *Pair) u32 {
    p.b = 7;
    return 1;
}

/// Zig evaluates the value before it writes the field, so what the value
/// wrote stays.
fn fieldFromCall() void {
    // expect: 193:5: error: cannot prove p.b == 0 (assert)
    var p: Pair = .{ .a = 0, .b = 0 };
    p.a = setB(&p);
    assert(p.b == 0);
}

test {
    try std.testing.expectEqual(2, enumTested(.green));
    try std.testing.expectEqual(1, enumTestedWrong(.blue));
    enumChanged(.green, .blue);
    enumAssigned();
    try std.testing.expectEqual(3, boolTested(true, &.{3}));
    try std.testing.expectEqual(1, unionTested(.{ .circle = 2 }));
    try std.testing.expectEqual(2, unionTestedWrong(.{ .circle = 2 }));
    var n: Node = .{ .shape = .{ .square = .{ .side = 3 } }, .count = 4 };
    var s: Shape = .{ .circle = 2 };
    try std.testing.expectEqual(2, circle(&s));
    try std.testing.expectEqual(7, total(&n));
    try std.testing.expect(nested(n));
    var x: u32 = 0;
    try std.testing.expectEqual(2, apart(&s, &x));
    try std.testing.expectEqual(2, onePath(&s, false));
    try std.testing.expectEqual(2, otherPath(&s, false));
    looped(&s, 1);
    try std.testing.expectEqual(1, elements(&.{ null, 1 }, 1));
    try std.testing.expectEqual(1, otherElement(&.{ 1, 1 }, 0, 1));
    reread(&n);
    try std.testing.expectEqual(0, typed(&s, 1));
    n.count = null;
    try std.testing.expectEqual(0, cleared(&n));
    try std.testing.expectEqual(0, aliased(&n, &n, 1));
}
