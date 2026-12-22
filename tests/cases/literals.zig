//@ check
//! String and array literals, `undefined`, and arrays used as slices.
const std = @import("std");
const assert = std.debug.assert;

/// A string literal is a slice of its bytes: escapes count once.
fn strings() void {
    const s: []const u8 = "a\n\x41";
    assert(s.len == 3);
    assert("".len == 0);
    const lines =
        \\ab
        \\cd
    ;
    assert(lines.len == 5);
    _ = s[2];
}

fn stringsWrong() u8 {
    // expect: 22:13: error: cannot prove 3 < s.len (index out of bounds)
    const s = "abc";
    return s[3];
}

/// An array literal knows its items.
fn arrays(i: usize) u32 {
    const xs = [_]u32{ 1, 2, 3 };
    assert(xs.len == 3);
    assert(xs[1] == 2);
    const ys: [2]u8 = .{ 4, 5 };
    assert(ys[0] == 4);
    if (i >= xs.len) return 0;
    return xs[i];
}

fn arraysWrong(i: usize) u32 {
    // expect: 40:5: error: cannot prove xs[i] <= 3 (assert)
    // expect: 40:14: error: cannot prove i < 3 (index out of bounds)
    const xs = [_]u32{ 1, 2, 3 };
    assert(xs[i] <= 3);
    return xs[2];
}

fn sum(xs: []const u32) u32 {
    var total: u32 = 0;
    for (xs) |x| total +%= x;
    return total;
}

//@ ensures |r| r <= 9
fn first(xs: []const u32) u32 {
    assert(xs.len > 0);
    return @min(xs[0], 9);
}

/// The address of a literal is a slice where one is expected.
fn addresses() u32 {
    const pair = .{ 1, 2 };
    const none = &.{};
    _ = .{ pair, none };
    return first(&.{ 1, 2 }) + first(&[_]u32{3});
}

fn addressesWrong() u32 {
    // expect: 66:12: error: cannot prove (&.{}).len > 0 (precondition)
    return first(&.{});
}

/// A pointer to an array is a slice where one is expected, and indexes as
/// the array.
fn pointers(p: *const [4]u32) u32 {
    assert(p.len == 4);
    for (p) |x| assert(x <= 4294967295);
    return first(p) + first(p[1..]) + @min(p[3], 1);
}

fn pointersWrong(p: *const [4]u32, i: usize) u32 {
    // expect: 80:13: error: cannot prove i < 4 (index out of bounds)
    // expect: 80:20: error: cannot prove (p[4..]).len > 0 (precondition)
    return p[i] +% first(p[4..]);
}

/// A slice of a local points at it, so a write through it changes it.
fn sliced() void {
    // expect: 92:5: error: cannot prove buffer[0] == 1 (assert)
    var buffer: [4]u8 = undefined;
    buffer[0] = 1;
    assert(buffer[0] == 1);
    const part = buffer[1..3];
    assert(part.len == 2);
    part[0] = 2;
    assert(buffer[0] == 1);
}

/// `undefined` may be anything.
fn unset() void {
    // expect: 99:5: error: cannot prove n == 0 (assert)
    var n: u32 = undefined;
    assert(n == 0);
    n = 3;
    assert(n == 3);
}

/// Only the item last assigned is known.
fn assigned(i: usize, j: usize) void {
    // expect: 116:5: error: cannot prove ys[i] == 6 (assert)
    const xs: [3]u8 = @splat(0);
    _ = xs[2];
    var ys: [3]u8 = undefined;
    if (i >= 3 or j >= 3) return;
    ys[i] = 5;
    ys[i] += 1;
    assert(ys[i] == 6);
    ys[j] = 7;
    assert(ys[j] == 7);
    assert(ys[i] == 6);
}

fn assignedWrong(i: usize) void {
    // expect: 123:7: error: cannot prove i < 3 (index out of bounds)
    // expect: 124:11: error: cannot prove ys[2] - 5 >= 0 (u8 overflow)
    var ys: [3]u8 = undefined;
    ys[i] = 5;
    ys[2] -= 5;
}

/// The fields beside the array keep their values.
const Stack = struct {
    items: [8]u32 = undefined,
    len: usize = 0,

    fn push(self: *Stack, x: u32) void {
        assert(self.len < 8);
        self.items[self.len] = x;
        self.len += 1;
    }

    fn pushWrong(self: *Stack, x: u32) void {
        // expect: 141:19: error: cannot prove self.len < 8 (index out of bounds)
        assert(self.len <= 8);
        self.items[self.len] = x;
        self.len += 1;
    }

    fn top(self: Stack) u32 {
        assert(self.len > 0 and self.len <= 8);
        return self.items[self.len - 1];
    }
};

fn local() u32 {
    var s: Stack = .{};
    s.items[s.len] = 3;
    s.len += 1;
    assert(s.len == 1);
    s.items[2] = 9;
    assert(s.items[2] == 9);
    return s.top();
}

/// A loop that assigns an item forgets the array, and nothing else.
fn filled() void {
    // expect: 168:9: error: cannot prove xs[0] == 1 (assert)
    var xs: [4]u8 = undefined;
    const n: u32 = 3;
    xs[0] = 1;
    for (0..4) |i| {
        assert(xs[0] == 1);
        xs[i] = 2;
    }
    assert(n == 3);
}

fn clear(xs: []u8) void {
    for (xs) |*x| x.* = 0;
}

/// A loop that writes through its captures writes memory.
fn captured(xs: []u8, ys: []u8) void {
    // expect: 184:5: error: cannot prove xs[0] == before (assert)
    if (xs.len == 0) return;
    const before = xs[0];
    for (ys) |*y| y.* = 0;
    assert(xs[0] == before);
}

fn cleared() void {
    // expect: 191:5: error: cannot prove xs[0] == 1 (assert)
    var xs = [_]u8{ 1, 2 };
    clear(&xs);
    assert(xs[0] == 1);
}

test {
    strings();
    try std.testing.expectEqual(2, arrays(1));
    try std.testing.expectEqual(3, arraysWrong(1));
    try std.testing.expectEqual(3, sum(&.{ 1, 2 }));
    try std.testing.expectEqual(4, addresses());
    try std.testing.expectEqual(4, pointers(&.{ 1, 2, 3, 4 }));
    sliced();
    assigned(0, 1);
    assignedWrong(2);
    var s: Stack = .{};
    s.push(3);
    s.pushWrong(4);
    try std.testing.expectEqual(4, s.top());
    _ = local();
    captured(&.{}, &.{});
    clear(&.{});
}

comptime {
    _ = .{ &stringsWrong, &addressesWrong, &pointersWrong, &unset, &filled, &cleared };
}
