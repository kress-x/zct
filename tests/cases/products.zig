//! What the facts say about two values bounds their product, however it is
//! written. Each function that is right has a twin with a bug.
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn area(w: u16, h: u16) u32 {
    return @as(u32, w) * h;
}

fn areaTooWide(w: u16, h: u32) u32 {
    // expect: 13:24: error: cannot prove @as(u32, w) * h <= 4294967295 (u32 overflow)
    return @as(u32, w) * h;
}

fn bounded(a: u32, b: u32) u32 {
    assert(a <= 1000 and b <= 1000);
    return a * b;
}

fn boundedTooHigh(a: u32, b: u32) u32 {
    // expect: 24:14: error: cannot prove a * b <= 4294967295 (u32 overflow)
    assert(a <= 100000 and b <= 100000);
    return a * b;
}

fn signed(a: i16, b: i16) i32 {
    return @as(i32, a) * b;
}

/// -32768 * -65536 is 2147483648.
fn signedTooWide(a: i16, b: i17) i32 {
    // expect: 34:24: error: cannot prove @as(i32, a) * b <= 2147483647 (i32 overflow)
    return @as(i32, a) * b;
}

/// A larger number has a larger square, ...
fn squares(a: u32, b: u32) void {
    assert(a <= b and b <= 1000);
    const square: u64 = @as(u64, a) * a;
    assert(square <= @as(u64, b) * b);
}

/// ... but not when it may be negative.
fn squaresOfSigned(a: i32, b: i32) void {
    // expect: 49:5: error: cannot prove square <= @as(i64, b) * b (assert)
    assert(-1000 <= a and a <= b and b <= 1000);
    const square: i64 = @as(i64, a) * a;
    assert(square <= @as(i64, b) * b);
}

fn pixel(px: []const u8, w: usize, h: usize, x: usize, y: usize) u8 {
    assert(w <= 4096 and h <= 4096);
    assert(px.len == h * w);
    assert(x < w and y < h);
    return px[y * w + x];
}

fn pixelSwapped(px: []const u8, w: usize, h: usize, x: usize, y: usize) u8 {
    // expect: 64:14: error: cannot prove y * h + x < px.len (index out of bounds)
    assert(w <= 4096 and h <= 4096);
    assert(px.len == h * w);
    assert(x < w and y < h);
    return px[y * h + x];
}

fn pixelPastRow(px: []const u8, w: usize, h: usize, x: usize, y: usize) u8 {
    // expect: 72:14: error: cannot prove y * w + x < px.len (index out of bounds)
    assert(w <= 4096 and h <= 4096);
    assert(px.len == h * w);
    assert(x <= w and y < h);
    return px[y * w + x];
}

fn row(px: []const u8, w: usize, h: usize, y: usize) []const u8 {
    assert(w <= 4096 and h <= 4096);
    assert(px.len == w * h);
    assert(y < h);
    return px[y * w ..][0..w];
}

fn rowPastEnd(px: []const u8, w: usize, h: usize, y: usize) []const u8 {
    // expect: 87:24: error: cannot prove w <= px[y * w ..].len (index out of bounds)
    assert(w <= 4096 and h <= 4096);
    assert(px.len == w * h);
    assert(y <= h);
    return px[y * w ..][0..w];
}

fn fill(px: []u8, w: usize, h: usize) void {
    assert(w <= 4096 and h <= 4096);
    assert(px.len == w * h);
    for (0..h) |y| {
        for (0..w) |x| px[y * w + x] = 0;
    }
}

fn fillPastRow(px: []u8, w: usize, h: usize) void {
    // expect: 103:30: error: cannot prove y * w + x < px.len (index out of bounds)
    assert(w <= 4096 and h <= 4096);
    assert(px.len == w * h);
    for (0..h) |y| {
        for (0..w + 1) |x| px[y * w + x] = 0;
    }
}

/// The order of the factors and how a product is written make no
/// difference.
fn written(a: u8, b: u8) void {
    const wide: u32 = a;
    assert((wide + 1) * b == b * wide + b);
}

fn writtenWrong(a: u8, b: u8) void {
    // expect: 117:5: error: cannot prove (wide + 1) * b == b * wide + a (assert)
    const wide: u32 = a;
    assert((wide + 1) * b == b * wide + a);
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    var px = "abcdef".*;
    try expectEqual(6, area(2, 3));
    try expectEqual(6, areaTooWide(2, 3));
    try expectEqual(6, bounded(2, 3));
    try expectEqual(6, boundedTooHigh(2, 3));
    try expectEqual(-6, signed(-2, 3));
    try expectEqual(-6, signedTooWide(-2, 3));
    squares(2, 3);
    squaresOfSigned(2, 3);
    try expectEqual('f', pixel(&px, 3, 2, 2, 1));
    try expectEqual('b', pixelSwapped(&px, 3, 2, 1, 0));
    try expectEqual('f', pixelPastRow(&px, 3, 2, 2, 1));
    try std.testing.expectEqualStrings("def", row(&px, 3, 2, 1));
    try std.testing.expectEqualStrings("def", rowPastEnd(&px, 3, 2, 1));
    written(2, 3);
    writtenWrong(3, 3);
    fill(&px, 3, 2);
    fillPastRow(px[0..0], 1, 0);
}
