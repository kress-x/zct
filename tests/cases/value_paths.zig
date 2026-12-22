//! The value of an `if`, `switch`, `orelse` or `catch` keeps what each of
//! its paths knows.
//@ check
const std = @import("std");

fn ends(last: bool, xs: *const [3]u8) u8 {
    const i: usize = if (last) 2 else 0;
    return xs[i];
}

fn endsWrong(last: bool, xs: *const [3]u8) u8 {
    // expect: 14:41: error: cannot prove i < 3 (index out of bounds)
    const i: usize = if (last) 3 else 0;
    return if (xs.len > i) xs[0] else xs[i];
}

fn scaled(kind: enum { one, ten, most }, x: u8) u16 {
    const factor: u16 = switch (kind) {
        .one => 1,
        .ten => 10,
        .most => 257,
    };
    return x * factor;
}

fn scaledWrong(kind: enum { one, most }, x: u8) u16 {
    // expect: 32:14: error: cannot prove x * factor <= 65535 (u16 overflow)
    const factor: u16 = switch (kind) {
        .one => 1,
        .most => 258,
    };
    return x * factor;
}

fn found(xs: []const u8, x: u8) u8 {
    if (xs.len == 0) return 0;
    return xs[std.mem.indexOfScalar(u8, xs, x) orelse 0];
}

fn foundWrong(xs: []const u8, x: u8) u8 {
    // expect: 42:14: error: cannot prove (std.mem.indexOfScalar(u8, xs, x) orelse 0) < xs.len (index out of bounds)
    return xs[std.mem.indexOfScalar(u8, xs, x) orelse 0];
}

//@ ensures |r| r <= 9
fn parse(c: u8) error{NotDigit}!u8 {
    if (c < '0' or c > '9') return error.NotDigit;
    return c - '0';
}

fn digit(c: u8, names: *const [11]u8) u8 {
    return names[parse(c) catch 10];
}

fn digitWrong(c: u8, names: *const [11]u8) u8 {
    // expect: 57:17: error: cannot prove (parse(c) catch 11) < 11 (index out of bounds)
    return names[parse(c) catch 11];
}

/// The two tests agree, since `n` remembers which path it came from.
fn agree(c: bool, xs: []const u8) u8 {
    const n = if (c) xs.len else 0;
    if (n == 0) return 0;
    std.debug.assert(c);
    return xs[n - 1];
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual('c', ends(true, "abc"));
    try std.testing.expectEqual('a', endsWrong(false, "abc"));
    try std.testing.expectEqual(20, scaled(.ten, 2));
    try std.testing.expectEqual(2, scaledWrong(.one, 2));
    try std.testing.expectEqual('b', found("ab", 'b'));
    try std.testing.expectEqual('b', foundWrong("ab", 'b'));
    try std.testing.expectEqual('d', digit('3', "abcdefghijk"));
    try std.testing.expectEqual('d', digitWrong('3', "abcdefghijk"));
    try std.testing.expectEqual('b', agree(true, "ab"));
}
