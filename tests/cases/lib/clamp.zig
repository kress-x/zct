//! Checked functions, a spec function and a law that
//! tests/cases/laws_elsewhere.zig uses from another file.
const std = @import("std");
const assert = std.debug.assert;

pub const limit = 10;

pub const Point = struct { x: u8, y: u8 };

//@ check
pub fn clamp(x: u8) u8 {
    return if (x > limit) limit else x;
}

//@ spec
pub fn small(x: u8) bool {
    return x <= limit;
}

//@ check
pub fn half(x: u8) u8 {
    //@ assert(small(x));
    return x / 2;
}

//@ check
pub fn swap(p: Point) Point {
    return .{ .x = p.y, .y = p.x };
}

//@ law
pub fn clampSmall(x: u8) void {
    assert(small(clamp(x)));
}

test "the law holds on samples" {
    for ([_]u8{ 0, 10, 11, 255 }) |x| clampSmall(x);
}
