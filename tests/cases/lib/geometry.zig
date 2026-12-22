//! Containers that tests/cases/containers.zig uses from another file.

const std = @import("std");
const assert = std.debug.assert;

const Coordinate = u16;

pub const Point = struct {
    x: Coordinate,
    y: Coordinate = 0,
    scale: u8 = factor,

    pub const factor: u8 = 2;
    pub const Kind = enum { near, far };

    pub fn origin() Point {
        return .{ .x = 0 };
    }

    //@ check
    //@ ensures |r| r <= most
    pub fn halved(p: Point, most: u16) u16 {
        assert(most < 1000);
        return @min(p.x / 2, most);
    }
};

pub const Shape = union(enum) {
    dot,
    circle: Circle,

    pub const Circle = struct { center: Point, radius: u8 };

    pub fn reset(s: *Shape) void {
        s.* = .dot;
    }
};

pub fn List(comptime T: type) type {
    return struct {
        items: []const T,

        pub const Node = struct { data: T, next: ?*const @This() };

        pub fn at(xs: @This(), i: usize) T {
            assert(i < xs.items.len);
            return xs.items[i];
        }
    };
}

/// The file itself is a struct too.
width: u8,
height: u8,

const steps = 4;
pub const most_turns = steps * 2;

/// A promise may name a constant that only this file can work out.
//@ check
//@ ensures |r| r <= most_turns
pub fn turns(n: u8) u8 {
    return @min(n, most_turns);
}
