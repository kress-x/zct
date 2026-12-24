//@ check

//! A generic function that no checked code calls is checked once, for any
//! type. zct assumes that operations on values of that type do not trap.

const std = @import("std");

fn Ring(comptime T: type) type {
    return struct {
        const Self = @This();

        items: []T,
        len: usize,

        fn room(self: *Self, n: usize) usize {
            // expect: 18:35: error: cannot prove self.items.len - (self.len + n) >= 0 (usize overflow)
            // expect: 18:47: error: cannot prove self.len + n <= 18446744073709551615 (usize overflow)
            return self.items.len - (self.len + n);
        }

        /// A call with the unknown type makes no second check of `room`.
        fn hasRoom(self: *Self) bool {
            return self.room(0) > 0;
        }

        fn first(self: *const Self) T {
            // expect: 28:30: error: cannot prove 0 < self.items.len (index out of bounds)
            return self.items[0];
        }
    };
}

fn sum(comptime T: type, a: T, b: T) T {
    return a + b;
}

fn at(xs: anytype, ys: []const u8, i: usize) u8 {
    // expect: 40:14: error: cannot prove i < ys.len (index out of bounds)
    _ = xs;
    return ys[i];
}

/// `next` is checked for `u8` alone, though the function that calls it is
/// checked for any type.
fn both(comptime T: type, x: T, n: u8) T {
    _ = next(u8, n);
    return x;
}

fn next(comptime T: type, a: T) T {
    // expect: 52:14: error: cannot prove a + 1 <= 255 (u8 overflow)
    return a + 1;
}

/// The size is no type, so the note names none. zct reads no function that
/// returns a container and has no parameter of type `type`.
fn Fixed(comptime size: usize) type {
    // expect: 59:12: error: unsupported construct: 'struct'
    return struct {
        bytes: [size]u8,

        fn get(xs: []const u8, i: usize) u8 {
            // expect: 64:22: error: cannot prove i < xs.len (index out of bounds)
            return xs[i];
        }
    };
}

test "the cases compile" {
    var items = [_]u8{ 1, 2 };
    var ring: Ring(u8) = .{ .items = &items, .len = 1 };
    try std.testing.expect(ring.hasRoom());
    try std.testing.expectEqual(1, ring.first());
    try std.testing.expectEqual(3, sum(u8, 1, 2));
    try std.testing.expectEqual(2, at({}, &items, 1));
    try std.testing.expectEqual(1, both(u8, 1, 2));
    try std.testing.expectEqual(1, Fixed(2).get(&items, 0));
}
