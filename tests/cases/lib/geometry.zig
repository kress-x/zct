//! Containers that tests/cases/containers.zig uses from another file.

const Coordinate = u16;

pub const Point = struct {
    x: Coordinate,
    y: Coordinate = 0,
    scale: u8 = factor,

    pub const factor: u8 = 2;
    pub const Kind = enum { near, far };
};

pub const Shape = union(enum) {
    dot,
    circle: Circle,

    pub const Circle = struct { center: Point, radius: u8 };
};

pub fn List(comptime T: type) type {
    return struct {
        items: []const T,

        pub const Node = struct { data: T, next: ?*const @This() };
    };
}

/// The file itself is a struct too.
width: u8,
height: u8,
