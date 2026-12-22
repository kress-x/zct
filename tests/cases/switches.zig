//@ check
//! What a prong knows of the value it was taken for: a capture of an enum, a
//! number, several variants or `else`, and prongs that many values share.
const std = @import("std");
const assert = std.debug.assert;

const Color = enum { red, green, blue };
const Token = union(enum) { plus, minus, times, over, open, close, number: u32, half: u32, word: []const u8 };

/// A capture of an enum is the value.
fn enumCapture(c: Color) void {
    switch (c) {
        .red => {},
        else => |other| {
            assert(other == c);
            assert(other != .red);
        },
    }
}

fn enumCaptureWrong(c: Color) void {
    // expect: 25:25: error: cannot prove other == .blue (assert)
    switch (c) {
        .red => {},
        else => |other| assert(other == .blue),
    }
}

/// So is one of a number, in its range.
fn numberCapture(n: u8) u8 {
    return switch (n) {
        0...9 => |digit| digit + 246,
        10 => 1,
        else => |other| other - 10,
    };
}

fn numberCaptureWrong(n: u8) u8 {
    // expect: 42:32: error: cannot prove digit + 247 <= 255 (u8 overflow)
    // expect: 43:31: error: cannot prove other - 11 >= 0 (u8 overflow)
    return switch (n) {
        0...9 => |digit| digit + 247,
        else => |other| other - 11,
    };
}

/// Variants with the same payload may share a capture.
fn severalVariants(t: Token) u32 {
    switch (t) {
        .number, .half => |n| return n / 2,
        else => return 0,
    }
}

fn severalVariantsWrong(t: Token) u32 {
    // expect: 58:40: error: cannot prove n + 1 <= 4294967295 (u32 overflow)
    switch (t) {
        .number, .half => |n| return n + 1,
        else => return 0,
    }
}

/// An `else` that many variants share is checked once, for any of them.
fn manyVariants(t: Token, xs: []const u8) u8 {
    switch (t) {
        .number => return 1,
        else => {
            if (xs.len < 2) return 0;
            return xs[1];
        },
    }
}

fn manyVariantsWrong(t: Token, xs: []const u8) u8 {
    // expect: 78:26: error: cannot prove 1 < xs.len (index out of bounds)
    switch (t) {
        .number => return 1,
        else => return xs[1],
    }
}

/// An `inline` prong is checked as one that is not.
fn inlined(c: Color, k: u8) u8 {
    // expect: 87:27: error: cannot prove k + 1 <= 255 (u8 overflow)
    switch (c) {
        inline .red, .green => |x| return if (x == .red) k / 2 else k,
        .blue => return k + 1,
    }
}

const Error = error{ Low, High };

fn bounded(n: u32) Error!u32 {
    if (n < 3) return error.Low;
    if (n > 9) return error.High;
    return n;
}

/// zct does not know which error a value holds, so each prong may run.
fn whichError(n: u32) u32 {
    // expect: 104:13: error: cannot prove n < 3 (assert)
    const x = bounded(n) catch |err| switch (err) {
        error.Low => {
            assert(n < 3);
            return 0;
        },
        error.High => return 9,
    };
    return x;
}

test {
    enumCapture(.green);
    enumCaptureWrong(.blue);
    try std.testing.expectEqual(5, numberCapture(15));
    try std.testing.expectEqual(4, numberCaptureWrong(15));
    try std.testing.expectEqual(2, severalVariants(.{ .half = 4 }));
    try std.testing.expectEqual(5, severalVariantsWrong(.{ .half = 4 }));
    try std.testing.expectEqual(5, manyVariants(.plus, &.{ 4, 5 }));
    try std.testing.expectEqual(5, manyVariantsWrong(.plus, &.{ 4, 5 }));
    try std.testing.expectEqual(2, inlined(.red, 4));
    try std.testing.expectEqual(0, whichError(1));
}

/// From four ranges up, each is one test, whose failure says that the
/// number is below or above it.
fn grade(n: u8, digits: *const [10]u8) u8 {
    return switch (n) {
        0...9 => digits[n],
        10...19 => digits[n - 10],
        20...29 => digits[n - 20],
        30...39 => digits[n - 30],
        else => n - 40,
    };
}

fn gradeWrong(n: u8, digits: *const [10]u8) u8 {
    // expect: 142:26: error: cannot prove n - 10 < 10 (index out of bounds)
    // expect: 145:19: error: cannot prove n - 40 >= 0 (u8 overflow)
    return switch (n) {
        0...9 => digits[n],
        10...20 => digits[n - 10],
        22...29 => digits[n - 20],
        30...39 => digits[n - 30],
        else => n - 40,
    };
}

test grade {
    try std.testing.expectEqual('3', grade(13, "0123456789"));
    try std.testing.expectEqual('3', gradeWrong(33, "0123456789"));
}
