//@ check
//! A value of a type that zct cannot read may be anything: code that tests it
//! takes each path, and code that unwraps it gets another such value.
const std = @import("std");
const assert = std.debug.assert;

/// zct does not read untagged unions.
const Bits = union { small: u8, large: u64 };

/// Nothing says which path is taken, so both are checked.
fn compared(a: *anyopaque, b: *anyopaque) u32 {
    // expect: 15:5: error: cannot prove n == 1 (assert)
    var n: u32 = 1;
    if (a == b) n = 2;
    assert(n == 1);
    return n;
}

fn bothPaths(a: *anyopaque, b: *anyopaque) u32 {
    var n: u32 = 1;
    if (a == b) n = 2;
    assert(n >= 1 and n <= 2);
    return n;
}

fn lookUp(map: *const std.StringHashMap(u8), name: []const u8) u8 {
    const found = map.get(name) orelse return 0;
    return found;
}

fn captured(map: *const std.StringHashMap(u8), name: []const u8) u8 {
    if (map.get(name)) |found| return found;
    return 0;
}

/// The error may be any, so the prong for one of them may run.
fn parsed(text: []const u8) u32 {
    const n = std.fmt.parseInt(u32, text, 10) catch |err| switch (err) {
        error.Overflow => return 1,
        error.InvalidCharacter => return 2,
    };
    return n;
}

/// What it gives has no known bound.
fn unbounded(text: []const u8) u32 {
    // expect: 49:14: error: cannot prove n + 1 <= 4294967295 (u32 overflow)
    const n = std.fmt.parseInt(u32, text, 10) catch return 0;
    return n + 1;
}

/// zct does not know which field holds a value.
fn untagged(b: Bits) u8 {
    // expect: 55:13: error: unsupported construct: field access
    return b.small;
}

/// `catch null` and `orelse error.X` turn one kind of value into the other.
fn asOptional(text: []const u8) ?u32 {
    return std.fmt.parseInt(u32, text, 10) catch null;
}

fn asError(x: ?u32) error{None}!u32 {
    return x orelse error.None;
}

fn half(x: u32) error{Odd}!u32 {
    if (x % 2 == 1) return error.Odd;
    return x / 2;
}

fn halfOrNull(x: u32) ?u32 {
    return half(x) catch null;
}

test {
    var a: u8 = 0;
    var b: u8 = 0;
    try std.testing.expectEqual(1, compared(&a, &b));
    try std.testing.expectEqual(1, bothPaths(&a, &b));
    var map: std.StringHashMap(u8) = .init(std.testing.allocator);
    defer map.deinit();
    try map.put("a", 1);
    try std.testing.expectEqual(1, lookUp(&map, "a"));
    try std.testing.expectEqual(0, captured(&map, "b"));
    try std.testing.expectEqual(2, parsed("x"));
    try std.testing.expectEqual(2, unbounded("1"));
    try std.testing.expectEqual(1, untagged(.{ .small = 1 }));
    try std.testing.expectEqual(null, asOptional("x"));
    try std.testing.expectError(error.None, asError(null));
    try std.testing.expectEqual(null, halfOrNull(3));
}
