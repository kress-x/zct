//@ check
//! Structs, enums and unions of another file, by dotted names, of a generic
//! function, as `@This()` and that contain themselves, and types zct cannot
//! read.

const std = @import("std");
const assert = std.debug.assert;
const geometry = @import("lib/geometry.zig");
const Area = @import("lib/geometry.zig");
const Point = geometry.Point;
const Circle = geometry.Shape.Circle;

/// A field keeps the range its own file gives it.
fn sum(p: geometry.Point) u32 {
    // expect: 16:22: error: cannot prove wide(p.x) + p.y <= 4294967295 (u32 overflow)
    return wide(p.x) + p.y;
}

fn wide(x: u32) u32 {
    return x;
}

fn sumPointer(p: *const geometry.Point) u16 {
    // expect: 25:16: error: cannot prove p.x + p.y <= 65535 (u16 overflow)
    return p.x + p.y;
}

/// An alias and the dotted name are one type.
fn alias(p: geometry.Point) Point {
    return p;
}

fn center(s: geometry.Shape) geometry.Point {
    return switch (s) {
        .dot => .{ .x = 1 },
        .circle => |c| c.center,
    };
}

fn defaults() void {
    const p: Point = .{ .x = 3 };
    assert(p.x == 3);
    assert(p.y == 0);
    // The default names a constant of the other file.
    assert(p.scale == 2);
}

fn radius(c: Circle) u8 {
    return c.radius / geometry.Point.factor;
}

fn far(k: geometry.Point.Kind) bool {
    return k == .far or k == geometry.Point.Kind.near;
}

fn area(a: Area) u8 {
    // expect: 58:20: error: cannot prove a.width * a.height <= 255 (u8 overflow)
    return a.width * a.height;
}

fn first(xs: geometry.List(u8)) u8 {
    // expect: 63:20: error: cannot prove 0 < xs.items.len (index out of bounds)
    return xs.items[0];
}

fn firstWide(xs: geometry.List(u16)) u16 {
    // expect: 68:20: error: cannot prove 0 < xs.items.len (index out of bounds)
    return xs.items[0];
}

fn data(n: geometry.List(u8).Node) u8 {
    // expect: 74:22: error: cannot prove next.data + 1 <= 255 (u8 overflow)
    const next = n.next orelse return n.data;
    return next.data + 1;
}

const Node = struct {
    value: u8,
    next: ?*Node,

    const Self = @This();

    fn last(self: *Self) *Node {
        var n = self;
        while (true) n = n.next orelse return n;
    }

    /// A write to a node may be to this one's neighbour, or to itself.
    fn setNext(self: *@This(), v: u8) void {
        // expect: 95:9: error: cannot prove self.value == before (assert)
        const next = self.next orelse return;
        const before = self.value;
        next.value = v;
        assert(next.value == v);
        assert(self.value == before);
    }
};

/// A tree through a slice, and a union that holds a struct that holds it.
const Tree = struct { children: []const Tree, label: Label };
const Label = union(enum) { none, of: *const Tree };

fn children(t: Tree) usize {
    // expect: 107:30: error: cannot prove t.children.len < o.children.len (index out of bounds)
    return switch (t.label) {
        .none => t.children.len,
        .of => |o| o.children[t.children.len].children.len,
    };
}

/// zct cannot read a many-item pointer, an opaque or an untagged union.
const Handle = opaque {};
const Raw = union { a: u8, b: u8 };
const Buffer = struct {
    ptr: [*]u8,
    len: usize,
    handle: ?*Handle,
    raw: Raw,
};

fn length(b: Buffer) usize {
    // expect: 124:18: error: cannot prove b.len + 1 <= 18446744073709551615 (usize overflow)
    if (b.handle == null) return 0;
    return b.len + 1;
}

fn pass(b: Buffer) [*]u8 {
    const p = b.ptr;
    return p;
}

fn index(b: Buffer) u8 {
    // expect: 134:17: error: unsupported construct: indexing
    return b.ptr[0];
}

fn touch(p: *anyopaque) void {
    _ = p;
}

fn leave(p: *const u8) void {
    _ = p;
}

/// A value zct cannot read may point at anything.
fn forgets(xs: []u8, b: Buffer, p: *anyopaque, k: *const u8) void {
    // expect: 154:5: error: cannot prove xs[0] == 7 (assert)
    // expect: 157:5: error: cannot prove xs[0] == 7 (assert)
    if (xs.len == 0) return;
    xs[0] = 7;
    leave(k);
    assert(xs[0] == 7);
    touch(p);
    assert(xs[0] == 7);
    xs[0] = 7;
    _ = pass(b);
    assert(xs[0] == 7);
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    const p: Point = .{ .x = 3, .y = 4 };
    const c: Circle = .{ .center = p, .radius = 8 };
    try expectEqual(7, sum(p));
    try expectEqual(7, sumPointer(&p));
    try expectEqual(3, alias(p).x);
    try expectEqual(3, center(.{ .circle = c }).x);
    try expectEqual(1, center(.dot).x);
    defaults();
    try expectEqual(4, radius(c));
    try expectEqual(true, far(.near));
    try expectEqual(6, area(.{ .width = 2, .height = 3 }));
    try expectEqual(5, first(.{ .items = &.{5} }));
    try expectEqual(5, firstWide(.{ .items = &.{5} }));
    try expectEqual(5, data(.{ .data = 5, .next = null }));
    var b: Node = .{ .value = 2, .next = null };
    var a: Node = .{ .value = 1, .next = &b };
    try expectEqual(&b, a.last());
    a.setNext(9);
    try expectEqual(9, b.value);
    const leaf: Tree = .{ .children = &.{}, .label = .none };
    try expectEqual(0, children(leaf));
    var bytes = [_]u8{ 1, 2 };
    const buffer: Buffer = .{ .ptr = &bytes, .len = 2, .handle = null, .raw = .{ .a = 1 } };
    try expectEqual(0, length(buffer));
    try expectEqual(1, index(buffer));
    var other: u8 = 0;
    forgets(&bytes, buffer, &other, &other);
}

/// The promise names a constant of the other file.
fn turned(n: u8, xs: *const [9]u8) u8 {
    return xs[geometry.turns(n)];
}

fn turnedWrong(n: u8, xs: *const [8]u8) u8 {
    // expect: 198:14: error: cannot prove geometry.turns(n) < 8 (index out of bounds)
    return xs[geometry.turns(n)];
}

test turned {
    try std.testing.expectEqual(2, turned(9, &@splat(2)));
    try std.testing.expectEqual(2, turnedWrong(1, &@splat(2)));
}
