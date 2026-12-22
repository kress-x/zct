//! An `inline` prong of a `switch` on a union is one prong for each of its
//! variants: its capture has that variant's type, so a call in it may call
//! another function on each.
//@ check
const std = @import("std");

const Small = struct {
    n: u8,

    //@ ensures |r| r <= 9
    fn get(s: Small) u8 {
        return @min(s.n, 9);
    }
};

const Large = struct {
    n: u32,

    fn get(l: Large) u32 {
        return l.n;
    }
};

const Either = union(enum) { small: Small, large: Large, none };

/// Only the variant whose `get` promises a small number is safe.
fn digit(e: Either, digits: *const [10]u8) u8 {
    // expect: 30:44: error: cannot prove x.get() < 10 (index out of bounds)
    return switch (e) {
        inline .small, .large => |x| digits[x.get()],
        .none => 0,
    };
}

fn digitSafe(e: Either, digits: *const [10]u8) u8 {
    return switch (e) {
        inline .small => |x| digits[x.get()],
        inline .large => |x| digits[@min(x.get(), 9)],
        .none => 0,
    };
}

const Pair = union(enum) { small: Small, large: Large };

/// `inline else` captures the payload, unlike `else`.
fn number(p: Pair) u32 {
    return switch (p) {
        inline else => |x| x.n,
    };
}

fn tenth(p: Pair, digits: *const [10]u8) u8 {
    switch (p) {
        inline else => |x| {
            const i = x.get();
            if (i >= 10) return 0;
            return digits[i];
        },
    }
}

fn tenthWrong(p: Pair, digits: *const [10]u8) u8 {
    // expect: 67:26: error: cannot prove i < 10 (index out of bounds)
    switch (p) {
        inline else => |x| {
            const i = x.get();
            return digits[i];
        },
    }
}

test "the checked functions run as plain Zig" {
    const small: Either = .{ .small = .{ .n = 3 } };
    const large: Pair = .{ .large = .{ .n = 4 } };
    try std.testing.expectEqual('3', digit(small, "0123456789"));
    try std.testing.expectEqual('3', digitSafe(small, "0123456789"));
    try std.testing.expectEqual(0, digit(.none, "0123456789"));
    try std.testing.expectEqual(0, digitSafe(.none, "0123456789"));
    try std.testing.expectEqual(4, number(large));
    try std.testing.expectEqual('4', tenth(large, "0123456789"));
    try std.testing.expectEqual('4', tenthWrong(large, "0123456789"));
}

fn Box(comptime T: type) type {
    return struct {
        item: T,

        fn get(b: @This()) T {
            return b.item;
        }
    };
}

const Boxes = union(enum) { byte: Box(u8), word: Box(u16) };

/// The two calls are of one method, each of its own type.
fn boxed(b: Boxes, table: *const [256]u8) u8 {
    // expect: 100:33: error: cannot prove x.get() < 256 (index out of bounds)
    return switch (b) {
        inline else => |x| table[x.get()],
    };
}

const Fields = union(enum) { a: struct { n: u8 }, b: struct { m: u16 } };

/// An `inline` prong is only for the variants it names, whose payloads
/// have the field.
fn named(f: Fields) u16 {
    const n = switch (f) {
        inline .a => |x| x.n,
        inline .b => |x| x.m,
    };
    return n;
}

test boxed {
    try std.testing.expectEqual(7, boxed(.{ .byte = .{ .item = 3 } }, &@splat(7)));
    try std.testing.expectEqual(5, named(.{ .b = .{ .m = 5 } }));
}
